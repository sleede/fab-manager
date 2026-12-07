# frozen_string_literal: true

require 'test_helper'

class ExportNotificationDeliveryTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper

  self.use_transactional_tests = false

  setup do
    @admin = users(:user1)
    @export = Export.create!(user: @admin, category: 'availabilities', export_type: 'index')
  end

  teardown do
    Notification.where(attached_object: @export).destroy_all
    @export.destroy!
    AvailabilitiesExportWorker.clear
  end

  test 'queue the export email once its notification commits' do
    assert_enqueued_emails 1 do
      Export.transaction do
        assert_no_enqueued_emails { notify }
        assert Notification.exists?(attached_object: @export)
      end
    end
  end

  test 'rolling back the export notification sends no email' do
    assert_no_enqueued_emails do
      Export.transaction do
        notify
        raise ActiveRecord::Rollback
      end
    end
    assert_not Notification.exists?(attached_object: @export)
  end

  test 'an export recipient can keep the in-app notification without email' do
    type = NotificationType.find_by!(name: 'notify_admin_export_complete')
    NotificationPreference.find_or_initialize_by(user: @admin, notification_type: type).update!(email: false, in_system: true)
    assert_no_enqueued_emails { notify }
    assert Notification.exists?(attached_object: @export, is_read: false)
  end

  private

  def notify
    NotificationCenter.call(type: :notify_admin_export_complete, receiver: @admin, attached_object: @export)
  end
end
