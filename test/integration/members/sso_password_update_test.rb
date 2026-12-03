# frozen_string_literal: true

require 'test_helper'
require 'helpers/auth_provider_helper'
require 'minitest/mock'

class SsoPasswordUpdateTest < ActionDispatch::IntegrationTest
  include AuthProviderHelper

  setup do
    @config_path = Rails.root.join('config/auth_provider.yml')
    @original_file = @config_path.binread if @config_path.exist?
    @original_config = Rails.configuration.auth_provider
    ProviderConfig.write_active_provider
    Rails.configuration.auth_provider = ProviderConfig.new
    @admin = users(:user1)
    @member = users(:user2)
    @initial_password = 'ValidPassword123!'
    @member.update!(password: @initial_password, password_confirmation: @initial_password)
  end

  teardown do
    Rails.configuration.auth_provider = @original_config
    @original_file ? @config_path.binwrite(@original_file) : FileUtils.rm_f(@config_path)
  end

  test 'an SSO member can change their password only after switching back to local authentication' do
    local_provider = AuthProvider.active
    external_provider = AuthProvider.create!(github_provider_params('Previous SSO'))
    @member.update!(provider: external_provider.strategy_name, uid: 'synthetic-sso-uid')

    switch_provider(external_provider)
    assert_equal external_provider, AuthProvider.active

    [@member, @admin].each do |operator|
      login_as(operator, scope: :user)
      assert_sso_password_refused
      assert_devise_sso_password_refused if operator == @member
    end

    switch_provider(local_provider)
    assert_equal local_provider, AuthProvider.active
    assert_nil @member.reload.auth_token

    login_as(@member, scope: :user)
    change_member_password(current_password: @initial_password)
    assert_response :ok
    assert @member.reload.valid_password?('Replacement123!')
    assert_equal external_provider.strategy_name, @member.provider
    assert_equal 'synthetic-sso-uid', @member.uid
  end

  test 'linked passwords stay managed by SSO until both the process and the database use local authentication' do
    local_provider = AuthProvider.active
    external_provider = AuthProvider.create!(github_provider_params('Previous SSO'))
    @member.update!(provider: external_provider.strategy_name, uid: 'synthetic-sso-uid')
    local_config = Rails.configuration.auth_provider
    login_as(@member, scope: :user)

    # SSO enabled in the database while this process still runs with the local configuration.
    switch_provider(external_provider)
    external_config = Rails.configuration.auth_provider
    Rails.configuration.stub(:auth_provider, -> { local_config }) do
      assert_sso_password_refused
      assert_devise_sso_password_refused
    end

    # Local provider back in the database while this process still runs with the SSO configuration.
    switch_provider(local_provider)
    Rails.configuration.stub(:auth_provider, -> { external_config }) do
      assert_sso_password_refused
      assert_devise_sso_password_refused
    end
  end

  test 'reactivating SSO disables local credentials and pending local reset links for linked accounts' do
    external_provider = AuthProvider.create!(github_provider_params('Previous SSO'))
    @member.update!(provider: external_provider.strategy_name, uid: 'synthetic-sso-uid')
    admin_password = 'AdminLocal123!'
    @admin.update!(password: admin_password, password_confirmation: admin_password)
    assert_local_sign_in(@member, @initial_password, :success)
    token = @member.send_reset_password_instructions

    switch_provider(external_provider)
    assert_local_sign_in(@member, @initial_password, :unauthorized)
    assert_local_sign_in(@admin, admin_password, :success)

    result = User.reset_password_by_token(reset_password_token: token, password: 'NewLocal123!', password_confirmation: 'NewLocal123!')
    assert result.errors[:password].present?
    assert @member.reload.valid_password?(@initial_password)
  end

  test 'a former SSO member still needs the current password and matching confirmation' do
    @member.update!(provider: 'oauth2-previous', uid: 'synthetic-sso-uid')
    login_as(@member, scope: :user)

    [{}, { current_password: 'Incorrect123!' }].each do |credentials|
      change_member_password(**credentials)
      assert_response :unprocessable_entity
      assert json_response(response.body)[:current_password].present?
    end
    change_member_password(current_password: @initial_password, password_confirmation: 'Different123!')
    assert_response :unprocessable_entity
    assert json_response(response.body)[:password_confirmation].present?
    assert @member.reload.valid_password?(@initial_password)
  end

  test 'an administrator can set a former SSO member password under local authentication' do
    @member.update!(provider: 'oauth2-previous', uid: 'synthetic-sso-uid')
    login_as(@admin, scope: :user)

    change_member_password
    assert_response :ok
    assert @member.reload.valid_password?('Replacement123!')
    assert_equal %w[oauth2-previous synthetic-sso-uid], @member.attributes.values_at('provider', 'uid')
  end

  test 'a former SSO member can recover their local password with a valid reset link' do
    @member.update!(provider: 'oauth2-previous', uid: 'synthetic-sso-uid')
    token = @member.send_reset_password_instructions

    put user_password_path(format: :json), params: { user: {
      reset_password_token: token, password: 'Recovered123!', password_confirmation: 'Recovered123!'
    } }.to_json, headers: default_headers

    assert_response :success
    assert @member.reload.valid_password?('Recovered123!')
    assert_nil @member.reset_password_token
    assert_equal %w[oauth2-previous synthetic-sso-uid], @member.attributes.values_at('provider', 'uid')
  end

  private

  def change_member_password(**overrides)
    credentials = { password: 'Replacement123!', password_confirmation: 'Replacement123!' }.merge(overrides)
    put member_path(@member.id), params: { user: credentials }.to_json, headers: default_headers
  end

  def assert_sso_password_refused
    change_member_password(current_password: @initial_password)
    assert_response :unprocessable_entity
    assert json_response(response.body)[:password].present?
    assert @member.reload.valid_password?(@initial_password)
  end

  # Devise's own account update route (PUT /users) acts on the signed-in holder and must refuse the same change.
  def assert_devise_sso_password_refused
    put user_registration_path, params: { user: { password: 'Replacement123!', password_confirmation: 'Replacement123!',
                                                  current_password: @initial_password } }, as: :json
    assert_response :unprocessable_entity
    assert json_response(response.body)[:errors][:password].present?
    assert @member.reload.valid_password?(@initial_password)
  end

  # Exercise the Devise database strategy at the HTTP boundary, then drop the session.
  def assert_local_sign_in(user, password, expected_status)
    post user_session_path, params: { user: { email: user.email, password: password } }, as: :json
    assert_response expected_status
    reset!
  end

  def switch_provider(provider)
    FabManager::Application.load_tasks unless Rake::Task.task_defined?('fablab:auth:switch_provider')
    Rake::Task['fablab:auth:switch_provider'].execute(Rake::TaskArguments.new([:provider], [provider.name]))
  end
end
