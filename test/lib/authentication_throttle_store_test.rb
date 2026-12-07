# frozen_string_literal: true

require 'test_helper'

class AuthenticationThrottleStoreTest < ActiveSupport::TestCase
  setup do
    @namespace = "fabmanager:test:auth:#{SecureRandom.uuid}"
  end

  test 'only explicitly trusted peers can supply adjacent client addresses' do
    throttle = store('AUTH_RATE_LINK_IP' => 1, 'AUTH_RATE_TRUSTED_PROXIES' => '192.0.2.10/32,2001:db8::10/128')
    assert_equal 0, throttle.retry_after(:link, request('192.0.2.20', '198.51.100.1'))
    assert_operator throttle.retry_after(:link, request('::ffff:192.0.2.20', '198.51.100.2')), :>, 0
    assert_equal 0, throttle.retry_after(:link, request('192.0.2.10', '198.51.100.1, 2001:db8::10'))
    assert_operator throttle.retry_after(:link, request('192.0.2.10', '198.51.100.2, 198.51.100.1, 2001:db8::10')), :>, 0
    assert_equal 0, throttle.retry_after(:link, request('192.0.2.10', '198.51.100.2'))
    assert_equal 0, throttle.retry_after(:link, request('192.0.2.10', 'invalid'))
    assert_operator throttle.retry_after(:link, request('192.0.2.10', '198.51.100.3,')), :>, 0
    # An explicit list replaces the private defaults.
    assert_equal 0, throttle.retry_after(:link, request('172.18.0.5', '198.51.100.4'))
    assert_operator throttle.retry_after(:link, request('172.18.0.5', '198.51.100.5')), :>, 0
  end

  test 'by default private proxies forward client addresses and IPv6 clients count per /64' do
    throttle = store('AUTH_RATE_LINK_IP' => 1)
    assert_equal 0, throttle.retry_after(:link, request('172.18.0.5', '198.51.100.1'))
    assert_equal 0, throttle.retry_after(:link, request('172.18.0.5', '198.51.100.2'))
    assert_operator throttle.retry_after(:link, request('10.0.0.9', '198.51.100.1')), :>, 0
    # Public peers never supply addresses, and a malformed hop keeps the last trusted address.
    assert_equal 0, throttle.retry_after(:link, request('198.51.100.3', '198.51.100.4'))
    assert_operator throttle.retry_after(:link, request('198.51.100.3', '198.51.100.5')), :>, 0
    assert_equal 0, throttle.retry_after(:link, request('172.18.0.5', 'invalid, 10.1.2.3'))
    assert_operator throttle.retry_after(:link, request('172.18.0.5', '10.1.2.3')), :>, 0
    assert_equal 0, throttle.retry_after(:link, request('2001:db8:1:2::10'))
    assert_operator throttle.retry_after(:link, request('2001:db8:1:2:ffff::1')), :>, 0
    assert_equal 0, throttle.retry_after(:link, request('2001:db8:1:3::10'))
  end

  test 'keys contain only opaque digests and Redis releases them at expiry' do
    throttle = store('AUTH_RATE_WINDOW_SECONDS' => 45, 'AUTH_RATE_RECOVERY_PAIR' => 1)
    client = request('192.0.2.1')
    email = 'cfg02-store@example.test'
    assert_equal 0, throttle.retry_after(:recovery, client, email)
    Sidekiq.redis do |redis|
      keys = redis.scan_each(match: "#{@namespace}:*").to_a
      assert_equal 3, keys.size
      keys.each do |key|
        assert_match(/\A#{Regexp.escape(@namespace)}:recovery:(ip|pair|id):[0-9a-f]{64}\z/, key)
        assert_includes 1..45, redis.ttl(key)
        redis.expire(key, 8)
      end
      assert_includes 1..8, throttle.retry_after(:recovery, client, email)
      keys.each do |key|
        assert_equal '1', redis.get(key)
        assert_includes 1..8, redis.ttl(key)
        redis.pexpireat(key, 1)
      end
      assert_equal 0, redis.exists(*keys)
    end
    assert_equal 0, throttle.retry_after(:recovery, client, email)
  end

  test 'two worker processes share an atomic allowance in Redis' do
    throttle = store('AUTH_RATE_LINK_IP' => 3)
    workers = Array.new(2) do
      reader, writer = IO.pipe
      pid = fork do
        reader.close
        accepted = 3.times.count { throttle.retry_after(:link, request('192.0.2.1')).zero? }
        writer.write(accepted.to_s)
        writer.close
        exit! 0
      end
      writer.close
      [pid, reader]
    end
    counts = workers.map do |pid, reader|
      _, status = Process.wait2(pid)
      assert_predicate status, :success?
      reader.read.to_i
    ensure
      reader.close
    end
    assert_equal 3, counts.sum
    assert_operator throttle.retry_after(:link, request('192.0.2.1')), :>, 0
  end

  private

  def store(env)
    AuthenticationThrottle.new(namespace: @namespace, env: env)
  end

  def request(peer, forwarded = nil)
    Rack::Request.new('REMOTE_ADDR' => peer, 'HTTP_X_FORWARDED_FOR' => forwarded)
  end
end
