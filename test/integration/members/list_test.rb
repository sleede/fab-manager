# frozen_string_literal: true

require 'test_helper'
require 'helpers/auth_provider_helper'
require 'minitest/mock'

class ListTest < ActionDispatch::IntegrationTest
  include AuthProviderHelper

  module SsoCallbackNamespace
    Users = Module.new
  end

  test 'all members' do
    list_members

    # Check response format & status
    assert_equal 200, response.status, response.body
    assert_match Mime[:json].to_s, response.content_type

    # Check that we have all users
    users = json_response(response.body)
    assert_equal User.members.count, users.size, 'some users are missing'

    # Check that users are ordered by id
    first_user = User.members.order(:id).limit(1).first
    last_user = User.members.order(id: :desc).limit(1).first
    assert_equal first_user.id, users.first[:id]
    assert_equal last_user.id, users.last[:id]
  end

  test 'inactivity uses the latest tracked sign-in and account age for members who never signed in' do
    Time.use_zone('America/Toronto') do
      travel_to Time.zone.local(2026, 3, 9, 10) do
        cutoff = Time.zone.local(2023, 3, 9, 10)
        old = cutoff - 1.second
        new_account = Time.zone.local(2026, 3, 1)
        set_history(:user2, current: new_account, previous: old, count: 2)
        old_login = set_history(:user3, current: old, previous: old, count: 2)
        never_signed_in = set_history(:user4, created: old)
        set_history(:user5, created: new_account)
        set_history(:user7, current: cutoff, previous: old, count: 2)
        set_history(:user8, previous: old)
        set_history(:user9, created: cutoff)
        set_history(:user10, created: nil)

        list_members(filter: 'inactive_for_3_years')
        assert_response :ok
        assert_equal [old_login.id, never_signed_in.id], json_response(response.body).pluck(:id)

        # The search alone finds this member, so an empty filtered result means the filter excluded it.
        list_members(search: users(:user8).username)
        assert_equal [users(:user8).id], json_response(response.body).pluck(:id)

        # A partially imported history can have a counter without timestamps.
        set_history(:user8, count: 1)
        list_members(filter: 'inactive_for_3_years', search: users(:user8).username)
        assert_response :ok
        assert_empty json_response(response.body)

        # A recent sign-in with a reset counter is still a recent sign-in.
        set_history(:user8, current: new_account, created: old)
        list_members(filter: 'inactive_for_3_years', search: users(:user8).username)
        assert_response :ok
        assert_empty json_response(response.body)
      end
    end
  end

  test 'a successful local login removes a returning member from the inactivity filter' do
    travel_to Time.zone.local(2026, 12, 5, 10) do
      old_login = Time.zone.local(2022, 12, 5, 10)
      member = set_history(:user2, current: old_login, previous: old_login, count: 1)
      password = 'ValidPassword123!'
      member.update!(password: password, password_confirmation: password)

      post user_session_path, params: { user: { email: member.email, password: password } }, as: :json
      assert_response :success
      assert_equal Time.current, member.reload.current_sign_in_at
      assert_equal old_login, member.last_sign_in_at

      reset!
      list_members(filter: 'inactive_for_3_years', search: member.username)
      assert_response :ok
      assert_empty json_response(response.body)
    end
  end

  test 'the OmniAuth callback refreshes the tracked sign-in of a returning SSO member' do
    travel_to Time.zone.local(2026, 12, 5, 10) do
      old_login = Time.zone.local(2022, 12, 5, 10)
      member = set_history(:user2, current: old_login, previous: old_login, count: 1)
      provider = AuthProvider.create!(github_provider_params('Inactivity test SSO'))
      member.update!(provider: provider.strategy_name, uid: 'returning-member')
      auth = OmniAuth::AuthHash.new(provider: provider.strategy_name, uid: member.uid, info: { mapping: {} })

      callback = sso_callback(provider, auth)
      callback.get "/users/auth/#{provider.strategy_name}/callback"
      assert_equal 302, callback.response.status
      assert_equal Time.current, member.reload.current_sign_in_at
      assert_equal old_login, member.last_sign_in_at

      list_members(filter: 'inactive_for_3_years', search: member.username)
      assert_response :ok
      assert_empty json_response(response.body)
    end
  end

  private

  def sso_callback(provider, auth)
    config = Struct.new(:strategy_name, :db).new(provider.strategy_name, provider)
    # Load the real provider-specific action without changing the suite's local-auth routes.
    Rails.configuration.stub(:auth_provider, config) do
      load Rails.root.join('app/controllers/users/omniauth_callbacks_controller.rb'), SsoCallbackNamespace
    end
    action = SsoCallbackNamespace::Users::OmniauthCallbacksController.action(provider.strategy_name)
    callback = lambda do |env|
      env['devise.mapping'] = Devise.mappings.fetch(:user)
      env['omniauth.auth'] = auth
      Rails.configuration.stub(:auth_provider, config) { action.call(env) }
    end
    stack = ActionDispatch::Cookies.new(
      ActionDispatch::Session::CookieStore.new(Warden::Manager.new(callback), key: '_inactivity_sso_test')
    )
    ActionDispatch::Integration::Session.new(->(env) { stack.call(Rails.application.env_config.merge(env)) })
  end

  def list_members(**filters)
    login_as(users(:user1), scope: :user)
    query = { search: '', order_by: 'id', page: 1, size: 20 }.merge(filters)
    post '/api/members/list', params: { query: query }, as: :json
  end

  def set_history(fixture, current: nil, previous: nil, count: 0, created: Time.zone.local(2020, 1, 1))
    users(fixture).tap do |member|
      member.update_columns(current_sign_in_at: current, last_sign_in_at: previous, # rubocop:disable Rails/SkipsModelValidations
                            sign_in_count: count, created_at: created)
    end
  end
end
