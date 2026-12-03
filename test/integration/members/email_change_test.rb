# frozen_string_literal: true

require 'test_helper'
require 'helpers/account_invitation_helper'
require 'minitest/mock'
require 'stripe/helper'
require 'pay_zen/helper'

class EmailChangeTest < ActionDispatch::IntegrationTest
  include AccountInvitationHelper
  include ActiveJob::TestHelper

  setup do
    @member = users(:user2)
    @admin = users(:user1)
    @password = SecurePassword.generate
    @member.update!(password: @password, password_confirmation: @password)
    @original = @member.email
    @requested = 'fm20-new@example.test'
    login_as(@member, scope: :user)
  end

  test 'a personal address change requires the current password' do
    [nil, 'incorrect'].each do |password|
      request_email(@requested, password)
      assert_response :unprocessable_entity
      assert json_response(response.body)[:current_password].present?
      assert_equal @original, @member.reload.email
      assert_nil @member.unconfirmed_email
    end
  end

  test 'the confirmed address remains operational when signup confirmation is optional' do
    Setting.set('confirmation_required', false, @admin)
    @member.update!(confirmed_at: nil)
    request_email(@requested, @password)
    assert_response :ok
    assert_equal @requested, @member.reload.unconfirmed_email
    assert_equal @original, @member.email
    assert_equal @original, @member.invoicing_profile.email
    assert_login(@original, :success)
    assert_login(@requested, :unauthorized)
    assert_nil @member.reload.confirmed_at
  end

  test 'only the latest delivered link activates login, recovery, billing and the payment customer' do
    invoices = @member.invoices.order(:id).map(&:attributes)
    assert_not_empty invoices
    invoice_jobs = InvoiceWorker.jobs.size
    original_reset = @member.send_reset_password_instructions
    request_email('fm20-first@example.test', @password)
    assert_response :success
    first = @member.reload.confirmation_token
    Stripe::Helper.stub(:enabled?, true) do
      assert_no_difference -> { StripeWorker.jobs.length } do
        request_email(@requested, @password)
        assert_response :success
      end
      assert_equal @requested, json_response(response.body)[:unconfirmed_email]
      assert_equal @member, User.with_reset_password_token(original_reset)
      assert User.confirm_by_token(first).errors.present?
      assert_equal @original, @member.reload.email
      assert_equal @original, @member.invoicing_profile.email
      assert_equal @original, payzen_customer_email
      assert_login(@requested, :unauthorized)
      assert_login(@original, :success)
      assert_not User.send_reset_password_instructions(email: @requested).persisted?
      assert User.send_reset_password_instructions(email: @original).persisted?

      link = delivered_confirmation_link(@requested)
      assert_difference -> { StripeWorker.jobs.length }, 1 do
        get link.request_uri
        assert_response :redirect
      end
      assert_equal ['update_customer_email', @member.id], StripeWorker.jobs.last['args']
    end
    assert_nil @member.reload.unconfirmed_email
    assert_equal @requested, @member.email
    assert_equal @requested, @member.invoicing_profile.email
    assert_equal @requested, payzen_customer_email
    assert_equal invoices, @member.invoices.order(:id).map(&:attributes)
    assert_equal invoice_jobs, InvoiceWorker.jobs.size
    assert_nil @member.reset_password_token
    assert User.confirm_by_token(@member.confirmation_token).errors.present?
    assert_login(@original, :unauthorized)
    assert_login(@requested, :success)
    assert_not User.send_reset_password_instructions(email: @original).persisted?
    assert User.send_reset_password_instructions(email: @requested).persisted?
  end

  test 'signup confirmation keeps its original lifetime' do
    Setting.set('confirmation_required', true, @admin)
    @member.update!(confirmed_at: nil)
    @member.resend_confirmation_instructions
    travel 4.days do
      assert_empty User.confirm_by_token(@member.reload.confirmation_token).errors
      assert @member.reload.confirmed?
    end
  end

  test 'a manager may edit a member but cannot redirect another privileged account' do
    manager = users(:user3)
    manager.add_role(:manager)
    login_as(manager, scope: :user)
    request_email(@requested)
    assert_response :success
    assert_equal @requested, @member.reload.unconfirmed_email
    put member_path(@admin.id), params: { user: { email: 'fm20-admin@example.test' } }, as: :json
    assert_response :unprocessable_entity
    assert json_response(response.body)[:email].present?
    assert_nil @admin.reload.unconfirmed_email
  end

  test 'Devise account updates also enforce the local and SSO email rules' do
    @member.update!(provider: 'oauth2-historical', uid: 'fm20-devise-id')
    external = Struct.new(:providable_type).new('OAuth2Provider')
    Rails.configuration.stub(:auth_provider, external) do
      put user_registration_path, params: { user: { email: @requested, current_password: @password } }, as: :json
      assert_response :unprocessable_entity
      assert_nil @member.reload.unconfirmed_email
    end
    put user_registration_path, params: { user: { email: @requested, current_password: @password } }, as: :json
    assert_response :success
    assert_equal @original, @member.reload.email
    assert_equal @requested, @member.unconfirmed_email
  end

  test 'an expired change can be renewed and the original link stays invalid' do
    request_email(@requested, @password)
    token = @member.reload.confirmation_token
    travel 4.days do
      assert User.confirm_by_token(token).errors.of_kind?(:email, :confirmation_period_expired)
      assert_equal @original, @member.reload.email
      User.send_confirmation_instructions(email: @requested)
      assert User.confirm_by_token(token).errors.present?
      assert_empty User.confirm_by_token(@member.reload.confirmation_token).errors
      assert_equal @requested, @member.reload.email
    end
  end

  test 'an unchanged address needs no password and an occupied address cannot be claimed' do
    request_email(" #{@original.upcase} ")
    assert_response :success
    assert_nil @member.reload.unconfirmed_email
    request_email(@admin.email, @password)
    assert_response :unprocessable_entity
    assert json_response(response.body)[:email].present?
    assert_nil @member.reload.unconfirmed_email

    request_email(@requested, @password)
    @admin.update!(email: @requested)
    assert_empty User.confirm_by_token(@admin.reload.confirmation_token).errors
    assert User.confirm_by_token(@member.reload.confirmation_token).errors.of_kind?(:email, :taken)
    assert_equal @original, @member.reload.email
  end

  test 'staff can propose a member address without the member password and cannot skip confirmation' do
    login_as(@admin, scope: :user)
    put member_path(@member.id), params: { user: { email: @requested, skip_reconfirmation: true, confirmed_at: Time.current } }, as: :json
    assert_response :success
    assert_equal @requested, @member.reload.unconfirmed_email
    assert_equal @original, @member.email
    login_as(users(:user3), scope: :user)
    request_email('fm20-other@example.test')
    assert_response :forbidden
    assert_equal @requested, @member.reload.unconfirmed_email
  end

  test 'a linked account follows SSO while active and can change locally after switching back' do
    @member.update!(provider: 'oauth2-historical', uid: 'fm20-synthetic-id')
    request_email(@requested, @password)
    token = @member.reload.confirmation_token
    external = Struct.new(:providable_type).new('OAuth2Provider')
    Rails.configuration.stub(:auth_provider, external) do
      [@admin, @member].each do |operator|
        login_as(operator, scope: :user)
        request_email('fm20-local@example.test', @password)
        assert_response :unprocessable_entity
        assert json_response(response.body)[:email].present?
      end
      assert User.confirm_by_token(token).errors[:email].present?
      assert_equal @original, @member.reload.email
      @member.set_data_from_sso_mapping('user.email', 'fm20-provider@example.test')
      @member.save!
      assert_equal 'fm20-provider@example.test', @member.reload.email
      assert_nil @member.unconfirmed_email
      assert_nil @member.confirmation_token
    end
    request_email(@requested, @password)
    assert_response :ok
    assert_equal @requested, @member.reload.unconfirmed_email
    assert_equal 'fm20-synthetic-id', @member.uid
    assert User.confirm_by_token(token).errors.present?
  end

  test 'confirming an invited address invalidates the old setup link and preserves the invitation' do
    @member.prepare_account_invitation
    @member.save!
    old_setup = @member.issue_invitation_token
    login_as(@admin, scope: :user)
    request_email(@requested)
    assert_response :success
    assert_equal @member, User.with_reset_password_token(old_setup)
    assert_empty User.confirm_by_token(@member.reload.confirmation_token).errors
    assert_nil User.with_reset_password_token(old_setup)
    assert @member.reload.password_invitation_pending?
    assert_nil User.find_for_database_authentication(email: @requested)
    assert User.send_reset_password_instructions(email: @requested).persisted?
  end

  private

  def payzen_customer_email
    PayZen::Helper.stub(:generate_shopping_cart, []) do
      PayZen::Helper.generate_customer(@member.id, @admin.id, [])[:email]
    end
  end

  def delivered_confirmation_link(address)
    Webpacker.instance.manifest.stub(:lookup!, ->(name, *) { "/packs-test/#{name}" }) do
      perform_enqueued_jobs(only: ActionMailer::MailDeliveryJob)
    end
    mail = ActionMailer::Base.deliveries.find { |message| message.to == [address] }
    assert mail, 'expected confirmation mail for the requested address'
    body = Nokogiri::HTML((mail.html_part || mail).decoded)
    URI(body.at_css('a[href*="confirmation_token"]')['href'])
  end

  def assert_login(address, status)
    reset!
    post user_session_path, params: { user: { email: address, password: @password } }, as: :json
    assert_response status
    reset!
  end

  def request_email(address, password = nil)
    put member_path(@member.id), params: { user: { email: address, current_password: password } }, as: :json
  end
end
