# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'

class AuthenticationThrottleTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  test 'a short burst of recovery requests receives a retry time' do
    3.times do
      recover('cfg02-local@example.test')
      assert_response :created
    end
    recover(' CFG02-LOCAL@EXAMPLE.TEST ')
    assert_limited
  end

  test 'known and absent addresses have the same normal and limited responses' do
    limits('AUTH_RATE_RECOVERY_PAIR' => 1)
    member = users(:user2)
    accepted = []
    denied = []
    [member.email, 'cfg02-absent@example.test'].each do |email|
      recover(email)
      assert_response :created
      accepted << response.body
      assert_no_enqueued_emails do
        recover(email.upcase)
        seconds = assert_limited
        assert_equal I18n.t('authentication_throttle.too_many_requests', seconds: seconds), json_response(response.body).fetch(:error)
        denied << json_response(response.body).keys
      end
    end
    assert_equal accepted.first, accepted.last
    assert_equal denied.first, denied.last
    assert_enqueued_emails 1
  end

  test 'one campus user does not spend another allowance and the address travels across networks' do
    limits('AUTH_RATE_RECOVERY_IP' => 2, 'AUTH_RATE_RECOVERY_PAIR' => 1, 'AUTH_RATE_RECOVERY_ID' => 2)
    first = 'cfg02-first@example.test'
    recover(first, '192.0.2.1')
    assert_response :created
    recover(first.upcase, '192.0.2.1')
    assert_limited
    recover('cfg02-second@example.test', '192.0.2.1')
    assert_response :created
    recover('cfg02-third@example.test', '192.0.2.1')
    assert_limited
    recover(first, '192.0.2.2')
    assert_response :created
    recover(first, '192.0.2.3')
    assert_limited
    recover('cfg02-third@example.test', '192.0.2.3')
    assert_response :created
  end

  test 'HTML confirmation and JSON recovery are independent and report the retry in the requested language' do
    limits('AUTH_RATE_CONFIRMATION_PAIR' => 1)
    email = 'cfg02-mail@example.test'
    2.times do
      post user_confirmation_path(locale: 'fr'), params: { user: { email: email } }
    end
    seconds = assert_limited
    assert_equal 'text/plain', response.media_type
    assert_equal I18n.t('authentication_throttle.too_many_requests', locale: :fr, seconds: seconds), response.body
    recover(email)
    assert_response :created
  end

  test 'login permits valid credentials and returns a retry before another password check' do
    limits('AUTH_RATE_LOGIN_IP' => 1)
    post user_session_path(format: :json), params: { user: {} }, as: :json
    assert_response :unauthorized
    member = users(:user2)
    password = 'Synthetic-Cfg02-Login!'
    member.update!(password: password, password_confirmation: password)
    credentials = { email: member.email, password: password }
    post user_session_path(format: :json), params: { user: credentials }, as: :json
    assert_response :success
    post user_session_path(format: :json), params: { user: {} }, as: :json
    assert_response :success
    delete destroy_user_session_path(format: :json), as: :json
    post user_session_path(format: :json), params: { user: credentials }, as: :json
    assert_limited
  end

  test 'password verification uses the signed-in member and is shared with account edits' do
    limits('AUTH_RATE_VERIFY_PAIR' => 1)
    post '/password/verify.json', params: { password: 'fixture' }, as: :json
    assert_response :unauthorized
    member = users(:user2)
    login_as(member, scope: :user)
    post '/password/verify.json', params: { password: 'fixture' }, as: :json
    assert_response :not_found
    put member_path(member.id), params: { user: { current_password: 'another-fixture' } }, as: :json
    assert_limited
    patch user_registration_path(format: :json), params: { user: { current_password: 'fixture' } }, as: :json
    assert_limited
    login_as(users(:user1), scope: :user)
    post '/password/verify.json', params: { password: 'fixture' }, as: :json
    assert_response :not_found
  end

  test 'redeeming tokens shares a network limit independent of recovery and migration mail' do
    limits('AUTH_RATE_LINK_IP' => 1, 'AUTH_RATE_RECOVERY_PAIR' => 1)
    email = 'cfg02-migrate@example.test'
    member = users(:user2)
    put user_password_path(format: :json), params: { user: { reset_password_token: 'invalid-fixture' } }, as: :json
    assert_response :unprocessable_entity
    get user_confirmation_path(format: :json), params: { confirmation_token: 'another-fixture' }
    assert_limited
    recover(email)
    assert_response :created
    login_as(member, scope: :user)
    post '/api/auth_providers/send_code', params: { email: email.upcase }, as: :json
    assert_limited
    put "/api/members/#{member.id}/merge", params: { token: 'fixture' }, as: :json
    assert_limited
  end

  # The shipped Compose file puts nginx on a private Docker network in front of Puma.
  test 'behind the shipped nginx each client keeps its own allowance without extra settings' do
    limits('AUTH_RATE_LOGIN_IP' => 7)
    nginx = '172.18.0.5'
    victim = users(:user2).email
    6.times { sign_in(victim, nginx, '203.0.113.66') }
    sign_in('cfg02-other@example.test', nginx, '203.0.113.66')
    assert_response :unauthorized
    sign_in(victim, nginx, '203.0.113.66')
    assert_limited
    [victim, 'cfg02-third@example.test'].each do |email|
      sign_in(email, nginx, '198.51.100.7')
      assert_response :unauthorized
    end
  end

  test 'counter unavailability gives a retryable generic 503 before dispatch and returns to normal' do
    member = users(:user2)
    disconnected = Redis.new(path: Rails.root.join('tmp', "cfg02-missing-#{SecureRandom.uuid}.sock").to_s, reconnect_attempts: 0)
    # Exercise a real connection refusal as well as an exhausted client pool.
    failures = [->(&operation) { operation.call(disconnected) }, ->(*) { raise ConnectionPool::TimeoutError }]
    failures.each do |failure|
      Sidekiq.stub(:redis, failure) do
        assert_no_enqueued_emails do
          [member.email, 'cfg02-absent@example.test'].each do |email|
            recover(email)
            assert_response :service_unavailable
            assert_equal '5', response.headers['Retry-After']
            assert_equal 'no-store', response.headers['Cache-Control']
            assert_equal({ error: I18n.t('authentication_throttle.service_unavailable', seconds: 5) }, json_response(response.body))
          end
        end
      end
    end
    recover(member.email)
    assert_response :created
    assert_enqueued_emails 1
  end

  private

  def limits(env)
    Rails.configuration.x.authentication_throttle = AuthenticationThrottle.new(namespace: "fabmanager:test:auth:#{SecureRandom.uuid}", env: env)
  end

  def recover(email, ip = '127.0.0.1')
    post user_password_path(format: :json), params: { user: { email: email } }, headers: { 'REMOTE_ADDR' => ip }, as: :json
  end

  def sign_in(email, peer, forwarded)
    post user_session_path(format: :json), params: { user: { email: email, password: 'wrong-fixture' } },
                                           headers: { 'REMOTE_ADDR' => peer, 'X-Forwarded-For' => forwarded }, as: :json
  end

  def assert_limited
    assert_response :too_many_requests
    assert_equal 'no-store', response.headers['Cache-Control']
    seconds = Integer(response.headers.fetch('Retry-After'))
    assert_includes 1..60, seconds
    seconds
  end
end
