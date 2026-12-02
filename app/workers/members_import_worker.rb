# frozen_string_literal: true

# Commit member changes and their report together; retries resume cleanup or notification from that checkpoint.
class MembersImportWorker
  include Sidekiq::Worker
  sidekiq_options retry: 5

  sidekiq_retries_exhausted do |job, _error|
    new.finish_failed(job.fetch('args').first)
  end

  def perform(import_id)
    process(import_id) { |record| Members::ImportService.import(record) }
  end

  def finish_failed(import_id)
    process(import_id) { [{ error: 'processing_failed' }] }
  end

  private

  def process(import_id)
    record = Import.find_by(id: import_id, category: 'members')
    return unless record

    record.with_lock do
      next if record.results

      report = if !record.user&.admin?
                 [{ error: 'not_authorized' }]
               elsif record.source_expires_at && record.source_expires_at <= Time.current
                 [{ error: 'source_expired' }]
               else
                 yield record
               end
      # A terminal outcome must also be recordable for a historical file over the current upload limit.
      record.update_columns(results: report.to_yaml, notification_pending: true, updated_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
    end
    record.with_lock { record.discard_member_source! }
    notify_completion(record)
  rescue StandardError => e
    # Exceptions from CSV data, model callbacks or notification adapters may contain submitted values: keep only the class.
    raise "Member import could not finish (#{e.class.name})", cause: nil
  end

  def notify_completion(record)
    notification = record.with_lock do
      next unless record.notification_pending? && record.user&.admin?

      type = NotificationType.find_by!(name: 'notify_admin_import_complete')
      # Commit the notification before its GlobalID can reach a mail worker.
      Notification.find_or_create_by!(receiver: record.user, attached_object: record, notification_type_id: type.id) do |item|
        item.is_read = true if NotificationPreference.find_by(user: record.user, notification_type: type)&.in_system == false
      end
    end
    record.with_lock do
      next unless record.notification_pending?

      if notification && record.user&.admin?
        type = NotificationType.find(notification.notification_type_id)
        raise 'Could not dispatch import notification' unless notification.deliver_with_preferences(record.user, type)
      end
      record.update!(notification_pending: false)
    end
  end
end
