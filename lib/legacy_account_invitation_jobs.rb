# frozen_string_literal: true

require 'sidekiq'

# Offline maintenance for the Rails 7 mail delivery envelope used before account invitations.
class LegacyAccountInvitationJobs
  WRAPPER = 'ActiveJob::QueueAdapters::SidekiqAdapter::JobWrapper'
  MAIL_JOB = 'ActionMailer::MailDeliveryJob'
  BATCH_SIZE = 100

  def initialize(redis, apply: false)
    @redis = redis
    @apply = apply
    @count = 0
  end

  def run
    @redis.smembers('queues').each { |name| scan_queue("queue:#{name}") }
    %w[schedule retry dead].each { |key| scan_set(key) }
    @count
  end

  def scan_queue(key)
    length = @redis.llen(key)
    (0...length).step(BATCH_SIZE) do |start|
      @redis.lrange(key, start, start + BATCH_SIZE - 1).each_with_index do |raw, offset|
        rewrite(raw) do |replacement|
          index = start + offset
          script = "if redis.call('lindex',KEYS[1],ARGV[1]) ~= ARGV[2] then return 0 end " \
                   "redis.call('lset',KEYS[1],ARGV[1],ARGV[3]); return 1"
          @redis.eval(script, keys: [key], argv: [index, raw, replacement])
        end
      end
    end
  end

  def scan_set(key)
    @redis.zscan_each(key) do |raw, _score|
      rewrite(raw) do |replacement|
        script = "local score = redis.call('zscore',KEYS[1],ARGV[1]); if not score then return 0 end " \
                 "redis.call('zrem',KEYS[1],ARGV[1]); redis.call('zadd',KEYS[1],score,ARGV[2]); return 1"
        @redis.eval(script, keys: [key], argv: [raw, replacement])
      end
    end
  end

  private

  def legacy_arguments(item)
    return unless item['class'] == WRAPPER && item['wrapped'] == MAIL_JOB

    envelope = item.fetch('args').first
    return unless envelope['job_class'] == MAIL_JOB

    args = envelope['arguments']
    return unless args.is_a?(Array) && args.first(3) == %w[UsersMailer notify_user_account_created deliver_now]

    mail_args = args.last['args'] if args.last.is_a?(Hash)
    return unless mail_args.is_a?(Array) && mail_args.size == 2 && mail_args.first.is_a?(Hash) && mail_args.last.is_a?(String)

    mail_args
  end

  def rewrite(raw)
    item = Sidekiq.load_json(raw)
    mail_args = legacy_arguments(item)
    return unless mail_args

    gid = GlobalID.parse(mail_args.first['_aj_globalid'])
    return unless gid && gid.app == GlobalID.app && gid.model_name == 'User'

    @count += 1
    return unless @apply

    password = mail_args.pop
    User.find_by(id: gid.model_id)&.replace_legacy_invitation(password)
    item.except!('error_message', 'error_backtrace')
    raise 'Queue changed during invitation maintenance; stop producers and workers and retry' unless yield(Sidekiq.dump_json(item)) == 1
  end
end
