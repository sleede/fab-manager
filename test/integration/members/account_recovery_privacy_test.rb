# frozen_string_literal: true

require 'test_helper'
require 'helpers/account_invitation_helper'
require 'minitest/mock'

class AccountRecoveryPrivacyTest < ActionDispatch::IntegrationTest
  include AccountInvitationHelper
  include ActiveJob::TestHelper

  setup do
    @member = users(:user2)
    @absent = 'cfg03-absent@example.test'
  end

  test 'password recovery returns the same JSON for an eligible and unknown address' do
    expected = post_json(user_password_path, @member.email)
    assert_equal 1, mail_jobs.size

    assert_equal expected, post_json(user_password_path, @absent)
    assert_response :created
    assert_equal 1, mail_jobs.size
  end

  test 'confirmation resend returns the same JSON for an eligible and unknown address' do
    @member.update!(confirmed_at: nil)
    expected = post_json(user_confirmation_path, @member.email)
    assert_equal 1, mail_jobs.size

    assert_equal expected, post_json(user_confirmation_path, @absent)
    assert_response :created
    assert_equal 1, mail_jobs.size
  end

  test 'password recovery treats unconfirmed, linked SSO and disabled accounts uniformly' do
    expected = post_json(user_password_path, @absent)
    @member.update!(confirmed_at: nil)
    assert_equal expected, post_json(user_password_path, @member.email)
    assert_equal 1, mail_jobs.size

    @member.update!(provider: 'oauth2-cfg03', uid: 'cfg03-synthetic-id')
    token_before = @member.reload.reset_password_token
    with_external_provider do
      assert_equal expected, post_json(user_password_path, @member.email)
      assert_equal token_before, @member.reload.reset_password_token
    end

    @member.update!(is_active: false)
    assert_equal expected, post_json(user_password_path, @member.email)
    assert_equal 1, mail_jobs.size
  end

  test 'confirmation resend sends nothing for a confirmed or disabled account, or an SSO-managed change' do
    expected = post_json(user_confirmation_path, @absent)
    assert_equal expected, post_json(user_confirmation_path, @member.email)
    @member.update!(confirmed_at: nil, is_active: false)
    assert_equal expected, post_json(user_confirmation_path, @member.email)
    assert_empty mail_jobs
    assert_nil @member.reload.confirmation_token

    requested = 'cfg03-pending@example.test'
    @member.update!(confirmed_at: Time.current, is_active: true)
    @member.update!(email: requested)
    @member.update!(provider: 'oauth2-cfg03', uid: 'cfg03-synthetic-id')
    token_before = @member.reload.confirmation_token
    with_external_provider do
      assert_no_difference -> { mail_jobs.size } do
        assert_equal expected, post_json(user_confirmation_path, requested)
        assert_equal expected, post_json(user_confirmation_path, @member.email)
      end
    end
    assert_equal token_before, @member.reload.confirmation_token
  end

  # Linking an account to SSO does not confirm it: the initial link stays its only way to sign in.
  test 'an unconfirmed account linked to SSO still receives its initial confirmation' do
    Setting.set('confirmation_required', true, users(:user1))
    @member.update!(confirmed_at: nil, provider: 'oauth2-cfg03', uid: 'cfg03-synthetic-id')
    with_external_provider do
      assert_not @member.reload.active_for_authentication?
      Webpacker.instance.manifest.stub(:lookup!, ->(name, *) { "/packs-test/#{name}" }) do
        assert_emails 1 do
          perform_enqueued_jobs(only: ActionMailer::MailDeliveryJob) do
            assert_equal post_json(user_confirmation_path, @absent), post_json(user_confirmation_path, @member.email)
          end
        end
      end
      mail = ActionMailer::Base.deliveries.last
      assert_equal [@member.email], mail.to
      assert_empty User.confirm_by_token(mail.body.decoded[/confirmation_token=([\w-]+)/, 1]).errors
      assert @member.reload.active_for_authentication?
    end
  end

  test 'malformed and blank addresses send no messages in either format' do
    [user_password_path, user_confirmation_path].each do |path|
      examples = ['not-an-email', '', nil]
      expected = post_json(path, @absent)
      expected_html = post_html(path, @absent)
      examples.each do |address|
        assert_equal expected, post_json(path, address)
        assert_equal expected_html, post_html(path, address)
      end
      # Hand-crafted bodies whose user entry is not an object, even naming a real account.
      [@member.email, [@member.email]].each { |body| assert_equal expected, post_json(path, nil, user: body) }
    end
    assert_empty mail_jobs
    put "#{user_password_path}.json", params: { user: @member.email }, as: :json
    assert_response :unprocessable_entity
  end

  test 'HTML redirects with the same notice for unknown and eligible accounts' do
    @member.update!(confirmed_at: nil, provider: 'oauth2-cfg03', uid: 'cfg03-synthetic-id')
    [user_password_path, user_confirmation_path].each do |path|
      expected = post_html(path, @absent)
      assert_response :redirect
      assert_equal new_user_session_path, URI(response.location).path
      assert @request.flash[:notice].present?
      with_external_provider { assert_equal expected, post_html(path, @member.email) }
      assert_equal expected, post_html(path, @member.email)
    end
    # No local reset under SSO; both confirmation requests reach this unconfirmed account.
    assert_equal 3, mail_jobs.size
  end

  test 'the notices and JSON contain no account information while eligible email actually arrives' do
    @member.update!(confirmed_at: nil)

    Webpacker.instance.manifest.stub(:lookup!, ->(name, *) { "/packs-test/#{name}" }) do
      assert_emails 2 do
        perform_enqueued_jobs(only: ActionMailer::MailDeliveryJob) do
          [user_password_path, user_confirmation_path].each do |path|
            assert_equal post_json(path, @absent), post_json(path, @member.email)
            assert_equal({}, JSON.parse(response.body))
          end
        end
      end
    end

    reset, confirmation = ActionMailer::Base.deliveries.last(2)
    assert_equal [@member.email], reset.to
    assert_equal [@member.email], confirmation.to
    assert_includes reset.body.decoded, 'reset_password_token='
    assert_includes confirmation.body.decoded, 'confirmation_token='
  end

  test 'forgot password still replaces a local invitation and resend uses the pending address' do
    @member.prepare_account_invitation
    @member.save!
    assert_enqueued_email_with UsersMailer, :notify_user_account_created, args: [@member] do
      assert_equal post_json(user_password_path, @absent), post_json(user_password_path, @member.email)
    end

    requested = 'cfg03-pending@example.test'
    @member.update!(email: requested)
    Webpacker.instance.manifest.stub(:lookup!, ->(name, *) { "/packs-test/#{name}" }) do
      assert_emails 1 do
        perform_enqueued_jobs(only: ActionMailer::MailDeliveryJob) do
          assert_equal post_json(user_confirmation_path, @absent), post_json(user_confirmation_path, requested)
        end
      end
    end
    assert_equal [requested], ActionMailer::Base.deliveries.last.to
    assert_equal requested, @member.reload.unconfirmed_email
    assert @member.password_invitation_pending?
  end

  test 'a pending SSO migration resends only the existing provider invitation' do
    @member.prepare_account_invitation
    @member.save!
    external = Struct.new(:providable_type, :name).new('OAuth2Provider', 'Synthetic provider')
    expected = post_json(user_password_path, @absent)

    Webpacker.instance.manifest.stub(:lookup!, ->(name, *) { "/packs-test/#{name}" }) do
      AuthProvider.stub(:active, external) do
        Rails.configuration.stub(:auth_provider, external) do
          assert_no_enqueued_emails do
            assert_equal expected, post_json(user_password_path, @member.email)
          end
          @member.update!(auth_token: Devise.friendly_token)
          assert_emails 1 do
            perform_enqueued_jobs(only: ActionMailer::MailDeliveryJob) do
              assert_equal expected, post_json(user_password_path, @member.email)
            end
          end
        end
      end
    end

    invitation = ActionMailer::Base.deliveries.last
    assert_equal [@member.email], invitation.to
    assert_includes invitation.text_part.decoded, 'sso-redirect?auth_token='
    assert_not_includes invitation.text_part.decoded, 'reset_password_token='
    assert_nil @member.reload.reset_password_token
  end

  private

  def with_external_provider(&)
    provider = Struct.new(:providable_type).new('OAuth2Provider')
    Rails.configuration.stub(:auth_provider, provider, &)
  end

  def post_html(path, address)
    post path, params: { user: { email: address } }, headers: { 'Accept' => 'text/html' }
    [response.status, response.media_type, response.location, response.body, @request.flash[:notice]]
  end

  def post_json(path, address, user: { email: address })
    post "#{path}.json", params: { user: user }, as: :json
    [response.status, response.media_type, response.location, response.body]
  end

  def mail_jobs
    enqueued_jobs.select { |job| job[:job] == ActionMailer::MailDeliveryJob }
  end
end
