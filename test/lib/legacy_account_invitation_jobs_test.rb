# frozen_string_literal: true

require 'test_helper'
require 'helpers/account_invitation_helper'
require 'legacy_account_invitation_jobs'
require 'minitest/mock'

class LegacyAccountInvitationJobsTest < ActiveSupport::TestCase
  include AccountInvitationHelper

  setup do
    @user = users(:user2)
    @legacy = 'Synthetic-Legacy-123!'
    @user.update!(password: @legacy, password_confirmation: @legacy)
    job = ActionMailer::MailDeliveryJob.new('UsersMailer', 'notify_user_account_created', 'deliver_now', args: [@user, @legacy])
    ActiveJob::QueueAdapters::SidekiqAdapter.new.enqueue(job)
    @wrapper = ActiveJob::QueueAdapters::SidekiqAdapter::JobWrapper
    @payload = @wrapper.jobs.pop
  end

  test 'old serialized deliveries replace the legacy credential and never log or mail it' do
    stream = StringIO.new
    logger = ActiveSupport::Logger.new(stream)
    ActionMailer::Base.stub(:logger, logger) do
      Webpacker.instance.manifest.stub(:lookup!, ->(name, *) { "/packs-test/#{name}" }) do
        @wrapper.new.perform(*Sidekiq.load_json(Sidekiq.dump_json(@payload)).fetch('args'))
      end
    end
    mail = ActionMailer::Base.deliveries.last
    assert_not @user.reload.valid_password?(@legacy)
    assert @user.password_invitation_pending?
    token = mail.text_part.decoded[/reset_password_token=([\w-]+)/, 1]
    assert token.present?
    assert_not stream.string.include?(token), 'invitation token logged'
    assert_not stream.string.include?(@legacy)
    assert_not([mail.text_part, mail.html_part].any? { |part| part.decoded.include?(@legacy) })
    assert_not ActionMailer::MailDeliveryJob.log_arguments
  end

  test 'a delayed legacy job cannot reactivate an account whose holder changed the password' do
    @user.update!(password: 'Already-Changed123!', password_confirmation: 'Already-Changed123!')
    assert_no_difference('ActionMailer::Base.deliveries.length') { @wrapper.new.perform(*@payload.fetch('args')) }
    assert_not @user.reload.password_invitation_pending?
    assert @user.valid_password?('Already-Changed123!')
  end

  test 'offline cleanup preserves unrelated jobs, ordering, retry state, and scheduled scores in Redis' do
    prefix = "test:fm15:#{SecureRandom.uuid}"
    keys = %w[queue schedule retry dead].map { |suffix| "#{prefix}:#{suffix}" }
    unrelated = Sidekiq.dump_json({ 'class' => 'OtherWorker', 'args' => [] })
    raw = Sidekiq.dump_json(@payload.merge('error_message' => @legacy))
    Sidekiq.redis do |redis|
      redis.rpush(keys.first, [unrelated, raw, unrelated])
      keys.drop(1).each { |key| redis.zadd(key, [[12.5, raw], [15, unrelated]]) }
      [false, true, true].each do |apply|
        cleaner = LegacyAccountInvitationJobs.new(redis, apply: apply)
        cleaner.scan_queue(keys.first)
        keys.drop(1).each { |key| cleaner.scan_set(key) }
        assert_equal apply, @user.reload.password_invitation_pending?
      end
      before, safe, after = redis.lrange(keys.first, 0, -1)
      assert_equal [unrelated, unrelated], [before, after]
      assert_not safe.include?(@legacy)
      clean = Sidekiq.load_json(safe)
      assert_equal @payload.fetch('jid'), clean.fetch('jid')
      assert_equal [{ '_aj_globalid' => @user.to_global_id.to_s }], clean.dig('args', 0, 'arguments', 3, 'args')
      keys.drop(1).each do |key|
        assert_equal [[safe, 12.5], [unrelated, 15.0]], redis.zrange(key, 0, -1, with_scores: true)
      end
      assert_not @user.valid_password?(@legacy)
    ensure
      redis.del(*keys)
    end
  end
end
