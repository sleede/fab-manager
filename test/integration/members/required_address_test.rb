# frozen_string_literal: true

require 'test_helper'
require 'helpers/auth_provider_helper'
require 'minitest/mock'

class RequiredAddressTest < ActionDispatch::IntegrationTest
  include AuthProviderHelper

  setup do
    @admin = users(:user1)
    Setting.set('address_required', true, @admin)
    Setting.set('payment_gateway', 'none', @admin)
  end

  test 'local registration requires a postal address and reports a complete profile when supplied' do
    Setting.set('public_registrations', true, @admin)
    Setting.set('confirmation_required', false, @admin)
    password = 'ValidPassword123!'
    user = member_attributes.merge(password: password, password_confirmation: password, cgu: '1')
    assert_no_difference 'User.count' do
      post user_registration_path(format: :json), params: { user: user }, as: :json
    end
    assert_response :unprocessable_entity

    user[:invoicing_profile_attributes] = { address_attributes: { address: '  ' } }
    assert_no_difference 'User.count' do
      post user_registration_path(format: :json), params: { user: user }, as: :json
    end
    assert_response :unprocessable_entity

    user[:invoicing_profile_attributes][:address_attributes][:address] = '12 Test Street'
    assert_difference 'User.count', 1 do
      post user_registration_path(format: :json), params: { user: user }, as: :json
    end
    assert_response :success
    assert_equal false, json_response(response.body)[:need_completion]
  end

  test 'local registration accepts an optional missing postal address' do
    Setting.set('address_required', false, @admin)
    Setting.set('public_registrations', true, @admin)
    Setting.set('confirmation_required', false, @admin)
    password = 'ValidPassword123!'
    user = member_attributes.merge(password: password, password_confirmation: password, cgu: '1')

    assert_difference 'User.count', 1 do
      post user_registration_path(format: :json), params: { user: user }, as: :json
    end
    assert_response :success
    assert_equal false, json_response(response.body)[:need_completion]
    assert_nil User.find(json_response(response.body)[:id]).invoicing_profile.address

    # The registration form also submits the empty optional field.
    user = user.merge(username: 'blank-address', email: 'blank-address@example.test',
                      invoicing_profile_attributes: { address_attributes: { address: '' } })
    assert_difference 'User.count', 1 do
      post user_registration_path(format: :json), params: { user: user }, as: :json
    end
    assert_response :success
    assert_equal false, json_response(response.body)[:need_completion]
  end

  test 'administrative creation respects required and optional postal addresses' do
    login_as(@admin, scope: :user)
    user = member_attributes
    assert_no_difference 'User.count' do
      post members_path, params: { user: user }, as: :json
    end
    assert_response :unprocessable_entity

    user[:invoicing_profile_attributes] = { address_attributes: { address: ' ' } }
    assert_no_difference 'User.count' do
      post members_path, params: { user: user }, as: :json
    end
    assert_response :unprocessable_entity

    user[:invoicing_profile_attributes][:address_attributes][:address] = '12 Test Street'
    assert_difference 'User.count', 1 do
      post members_path, params: { user: user }, as: :json
    end
    assert_response :created
    assert_equal false, json_response(response.body)[:need_completion]

    Setting.set('address_required', false, @admin)
    optional_user = user.except(:invoicing_profile_attributes).merge(username: 'optional-address', email: 'optional-address@example.test')
    assert_difference 'User.count', 1 do
      post members_path, params: { user: optional_user }, as: :json
    end
    assert_response :created
    assert_equal false, json_response(response.body)[:need_completion]
    assert_nil User.find(json_response(response.body)[:id]).invoicing_profile.address
  end

  test 'an SSO account stays incomplete until a nonblank postal address is submitted' do
    member = sso_sign_up('sso-address')
    assert_equal({ 'email' => 'sso-address@example.test', 'first_name' => 'Postal', 'last_name' => 'Fixture', 'external_id' => nil },
                 member.invoicing_profile.slice(:email, :first_name, :last_name, :external_id))

    login_as(member, scope: :user)
    get member_path(member), as: :json
    assert_response :ok
    assert_equal true, json_response(response.body)[:need_completion]
    Setting.set('address_required', false, @admin)
    get member_path(member), as: :json
    assert_equal false, json_response(response.body)[:need_completion], 'the postal address is the only missing field'
    Setting.set('address_required', true, @admin)

    [nil, '', '   '].each do |address|
      assert_no_difference 'Address.count' do
        submit_address(member, address)
      end
      assert_response :unprocessable_entity
      assert_nil member.reload.invoicing_profile.address
    end

    submit_address(member, '12 Test Street')
    assert_response :ok
    assert_equal false, json_response(response.body)[:need_completion]
    assert_equal '12 Test Street', member.reload.invoicing_profile.address.address
  end

  test 'an SSO account with a mapped billing field keeps its identity and still needs a postal address' do
    member = sso_sign_up('sso-billing', 'profile.external_id' => 'SSO-42')
    assert_equal({ 'email' => 'sso-billing@example.test', 'first_name' => 'Postal', 'last_name' => 'Fixture', 'external_id' => 'SSO-42' },
                 member.invoicing_profile.slice(:email, :first_name, :last_name, :external_id))
    assert_equal true, member.need_completion?
  end

  private

  # Signs up through the real OmniAuth callback; every required field except the postal address comes from the provider.
  def sso_sign_up(uid, extra_mapping = {})
    params = github_provider_params("Required address SSO #{uid}")
    params[:auth_provider_mappings_attributes] << { api_data_type: 'json', api_endpoint: 'https://api.github.com/user',
                                                    api_field: 'email', local_field: 'email', local_model: 'user' }
    provider = AuthProvider.create!(params)
    mapping = { 'user.username' => uid, 'user.email' => "#{uid}@example.test", 'user.group_id' => Group.first.id,
                'profile.first_name' => 'Postal', 'profile.last_name' => 'Fixture', 'profile.phone' => '0123456789',
                'profile.gender' => true, 'profile.birthday' => '1990-01-01' }.merge(extra_mapping)
    auth = OmniAuth::AuthHash.new(provider: provider.strategy_name, uid: uid, info: { mapping: mapping })

    callback = sso_callback(provider, auth)
    assert_difference 'User.count', 1 do
      callback.get "/users/auth/#{provider.strategy_name}/callback"
    end
    assert_equal 302, callback.response.status
    member = User.find_by!(provider: provider.strategy_name, uid: uid)
    assert_nil member.invoicing_profile.address
    assert member.wallet
    member
  end

  def member_attributes
    {
      username: 'address-check',
      email: 'address-check@example.test',
      group_id: Group.first.id,
      profile_attributes: { first_name: 'Postal', last_name: 'Fixture', phone: '0123456789' },
      statistic_profile_attributes: { gender: true, birthday: '1990-01-01' }
    }
  end

  def submit_address(member, address)
    attributes = { id: member.invoicing_profile.id, address_attributes: { address: address } }
    patch member_path(member.id), params: { user: { invoicing_profile_attributes: attributes } }, as: :json
  end

  def sso_callback(provider, auth)
    config = Struct.new(:strategy_name, :db).new(provider.strategy_name, provider)
    # Load the real provider-specific action without changing the suite's local-auth routes.
    # Each provider gets a fresh named namespace because the controller class body runs once per load.
    namespace = self.class.const_set("SsoCallback#{provider.id}", Module.new)
    namespace.const_set(:Users, Module.new)
    Rails.configuration.stub(:auth_provider, config) do
      load Rails.root.join('app/controllers/users/omniauth_callbacks_controller.rb'), namespace
    end
    action = namespace::Users::OmniauthCallbacksController.action(provider.strategy_name)
    callback = lambda do |env|
      env['devise.mapping'] = Devise.mappings.fetch(:user)
      env['omniauth.auth'] = auth
      Rails.configuration.stub(:auth_provider, config) { action.call(env) }
    end
    stack = ActionDispatch::Cookies.new(
      ActionDispatch::Session::CookieStore.new(Warden::Manager.new(callback), key: '_required_address_sso_test')
    )
    ActionDispatch::Integration::Session.new(->(env) { stack.call(Rails.application.env_config.merge(env)) })
  end
end
