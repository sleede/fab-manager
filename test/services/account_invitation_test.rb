# frozen_string_literal: true

require 'test_helper'
require 'helpers/account_invitation_helper'
require 'minitest/mock'
require 'helpers/auth_provider_helper'

class AccountInvitationTest < ActiveSupport::TestCase
  include AccountInvitationHelper

  include ActiveJob::TestHelper
  include AuthProviderHelper

  setup do
    @operator = users(:user1)
    Setting.set('online_payment_module', false, @operator)
    @supplied = 'Synthetic-Submitted-123!'
  end

  test 'privileged creation never installs the submitted member password' do
    user = create_account(:member)
    assert_not user.reload.valid_password?(@supplied), 'the creator knows a usable password'
  end

  %i[admin manager member].each do |role|
    test "#{role} invitation queues only an account reference" do
      user = create_account(role)
      job = enqueued_jobs.find { |entry| entry[:args].include?('notify_user_account_created') }
      assert job, 'missing account invitation job'
      args = job[:args].last.fetch('args')
      assert_equal 1, args.length, 'unexpected credential in serialized arguments'
      assert_equal user.to_global_id.to_s, args.first.fetch('_aj_globalid')
      assert user.has_role?(role)
      generated = user.password
      assert_not user.valid_password?(@supplied)
      mail = deliver_invitation(user)
      [mail.text_part, mail.html_part].each do |part|
        assert_not([@supplied, generated].any? { |credential| part.decoded.include?(credential) }, 'credential in delivered invitation')
      end
    end
  end

  test 'serialized invitation delivers a trusted limited-use link and preserves independent account state' do
    user = create_account(:member)
    original = user.attributes.values_at('confirmed_at', 'validated_at', 'is_active')
    assert_nil User.find_for_database_authentication(email: user.email)
    mail = deliver_invitation(user)
    token = local_token(mail)
    assert mail.multipart?
    assert_equal [user.email], mail.to
    [mail.text_part, mail.html_part].each do |part|
      assert_not part.decoded.include?(@supplied)
      assert part.decoded.include?(token)
    end
    link = mail.text_part.decoded.lines.find { |line| line.include?('reset_password_token=') }
    assert_equal URI(Rails.application.routes.url_helpers.root_url).host, URI(link.strip).host
    assert_not_equal token, user.reload.reset_password_token
    result = redeem(token)
    assert_empty result.errors
    assert_not user.reload.password_invitation_pending?
    assert user.valid_password?('Holder-Selected123!')
    assert_equal original, user.attributes.values_at('confirmed_at', 'validated_at', 'is_active')
    assert user.has_role?(:member)
    assert_equal user, User.find_for_database_authentication(email: user.email)
    assert redeem(token).errors[:reset_password_token].present?
    assert_no_difference('ActionMailer::Base.deliveries.length') { deliver_invitation(user) }
  end

  test 'recovery issues a replacement and expiry leaves the invitation pending' do
    user = create_account(:manager)
    first = local_token(deliver_invitation(user))
    assert_enqueued_with(job: ActionMailer::MailDeliveryJob) { user.send_reset_password_instructions }
    assert redeem(first).errors[:reset_password_token].present?
    second = local_token(deliver_invitation(user))
    assert redeem(first).errors[:reset_password_token].present?
    travel Devise.reset_password_within + 1.minute do
      assert redeem(second).errors[:reset_password_token].present?
      assert user.reload.password_invitation_pending?
    end
  end

  test 'a failed delivery can be retried from the same serialized job' do
    user = create_account(:admin)
    previous = ActionMailer::Base.delivery_method
    ActionMailer::Base.delivery_method = Class.new(Mail::TestMailer) do
      def deliver!(_mail) = raise(IOError, 'synthetic delivery failure')
    end
    error = assert_raises(IOError) { deliver_invitation(user) }
    assert_equal 'synthetic delivery failure', error.message
    assert user.reload.password_invitation_pending?
    ActionMailer::Base.delivery_method = previous
    assert_empty redeem(local_token(deliver_invitation(user))).errors
  ensure
    ActionMailer::Base.delivery_method = previous
  end

  test 'rolling back creation does not leave an invitation job' do
    User.transaction(requires_new: true) do
      create_account(:manager)
      raise ActiveRecord::Rollback
    end
    assert_nil User.find_by(username: 'invited-manager')
    assert_not(enqueued_jobs.any? { |job| job[:args].include?('notify_user_account_created') })
  end

  test 'an external invitation reuses the migration token and offers no local authentication' do
    AuthProvider.active.update!(status: 'previous')
    provider = AuthProvider.create!(github_provider_params('Synthetic provider'))
    # Exercise the external provider in the database while the test process retains its local config.
    provider.stub(:write_reload_config, nil) { provider.update!(status: 'active') }
    user = create_account(:member)
    migration = user.reload.auth_token
    assert migration.present?
    mail = deliver_invitation(user)
    assert mail.text_part.decoded.include?("auth_token=#{migration}")
    assert_not mail.html_part.decoded.include?('reset_password_token')
    assert_nil user.reload.reset_password_token
    assert_equal migration, user.auth_token
    assert_nil User.find_for_database_authentication(email: user.email)
    token = user.issue_invitation_token
    assert redeem(token).errors[:password].present?
  end

  private

  # Execute the payload through Sidekiq's actual Rails adapter and worker after a JSON round trip.
  def deliver_invitation(user)
    stored = enqueued_jobs.reverse.find { |job| job[:args].include?('notify_user_account_created') }
    enqueue = ActiveJob::Base.deserialize(stored.stringify_keys)
    queue = ActiveJob::QueueAdapters::SidekiqAdapter::JobWrapper
    ActiveJob::QueueAdapters::SidekiqAdapter.new.enqueue(enqueue)
    item = Sidekiq.load_json(Sidekiq.dump_json(queue.jobs.pop))
    arguments = item['args'].first.fetch('arguments').last.fetch('args')
    assert arguments == [{ '_aj_globalid' => user.to_global_id.to_s }], 'unexpected serialized invitation arguments'
    Webpacker.instance.manifest.stub(:lookup!, ->(name, *) { "/packs-test/#{name}" }) do
      queue.new.perform(*item['args'])
    end
    ActionMailer::Base.deliveries.last
  end

  def redeem(token)
    User.reset_password_by_token(reset_password_token: token, password: 'Holder-Selected123!', password_confirmation: 'Holder-Selected123!')
  end

  def local_token(mail)
    mail.text_part.decoded[/reset_password_token=([\w-]+)/, 1].tap { |token| assert token.present? }
  end

  def create_account(role)
    attrs = {
      email: "invited-#{role}@example.test", username: "invited-#{role}", group_id: Group.first.id,
      password: @supplied, password_confirmation: @supplied,
      profile_attributes: { first_name: 'Test', last_name: role.to_s, phone: '0000000000' },
      invoicing_profile_attributes: { address_attributes: { address: '1 Test Street' } },
      statistic_profile_attributes: { gender: true, birthday: Date.new(1990, 1, 1) }
    }
    if role == :member
      user = User.new(attrs)
      assert Members::MembersService.new(user).create(@operator, attrs)
      user
    else
      result = UserService.public_send("create_#{role}", attrs)
      assert result[:saved]
      result[:user]
    end
  end
end
