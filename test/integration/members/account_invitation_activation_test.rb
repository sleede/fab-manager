# frozen_string_literal: true

require 'test_helper'
require 'helpers/account_invitation_helper'
require 'minitest/mock'

class AccountInvitationActivationTest < ActionDispatch::IntegrationTest
  include AccountInvitationHelper

  test 'an invitation sets a password while email confirmation and administrative validation stay independent' do
    operator = users(:user1)
    Setting.set('confirmation_required', true, operator)
    Setting.set('online_payment_module', false, operator)
    login_as(operator, scope: :user)
    attrs = {
      username: 'invited-http', email: 'invited-http@example.test', password: 'Creator-Known123!', password_confirmation: 'Creator-Known123!',
      group_id: Group.first.id, profile_attributes: { first_name: 'Test', last_name: 'Member', phone: '0000000000' },
      invoicing_profile_attributes: { address_attributes: { address: '1 Test Street' } },
      statistic_profile_attributes: { gender: true, birthday: Date.new(1990, 1, 1) }
    }
    post members_path, params: { user: attrs }, as: :json
    assert_response :created
    user = User.find_by!(email: attrs[:email])
    reset!

    post user_session_path, params: { user: { email: user.email, password: attrs[:password] } }, as: :json
    assert_response :unauthorized
    mail = Webpacker.instance.manifest.stub(:lookup!, ->(name, *) { "/packs-test/#{name}" }) do
      UsersMailer.notify_user_account_created(user).deliver_now
    end
    token = mail.text_part.decoded[/reset_password_token=([\w-]+)/, 1]
    put user_password_path(format: :json), params: { user: {
      reset_password_token: token, password: 'Holder-Selected123!', password_confirmation: 'Holder-Selected123!'
    } }, as: :json
    assert_response :success
    assert json_response(response.body)[:sign_in_required]
    assert user.reload.valid_password?('Holder-Selected123!')
    assert_not user.password_invitation_pending?
    assert_nil user.confirmed_at
    assert_nil user.validated_at
    get member_path(user.id), as: :json
    assert_response :unauthorized

    user.confirm
    post user_session_path, params: { user: { email: user.email, password: 'Holder-Selected123!' } }, as: :json
    assert_response :success
    assert_nil user.reload.validated_at
  end

  test 'staff cannot choose the password of an account whose invitation is still pending' do
    member = users(:user2)
    member.prepare_account_invitation
    member.save!(validate: false)
    login_as(users(:user1), scope: :user)

    put member_path(member.id), params: { user: { password: 'Staff-Chosen123!', password_confirmation: 'Staff-Chosen123!' } }, as: :json
    assert_response :unprocessable_entity
    assert json_response(response.body)[:password].present?
    assert_not member.reload.valid_password?('Staff-Chosen123!')
    assert member.password_invitation_pending?

    token = member.issue_invitation_token
    accepted = User.reset_password_by_token(reset_password_token: token, password: 'Holder-Selected123!',
                                            password_confirmation: 'Holder-Selected123!')
    assert_empty accepted.errors
    put member_path(member.id), params: { user: { password: 'Staff-Chosen123!', password_confirmation: 'Staff-Chosen123!' } }, as: :json
    assert_response :success
    assert member.reload.valid_password?('Staff-Chosen123!')
  end
end
