# frozen_string_literal: true

require 'tempfile'

# Asynchronously export all the availabilities to an excel sheet.
class AvailabilitiesExportWorker
  include Sidekiq::Worker

  sidekiq_retries_exhausted do |job, _error|
    export = Export.find_by(id: job.fetch('args').first, category: 'availabilities', export_type: 'index')
    export&.discard_unpublished_availabilities!
  end

  def perform(export_id)
    Export.transaction do
      # A pending request is queued again when it is reused; a delivery already rendering it keeps the row locked.
      export = Export.lock('FOR UPDATE SKIP LOCKED').find_by(id: export_id)
      next unless export

      raise SecurityError, 'Not allowed to export' unless export.user.admin?
      raise KeyError, 'Wrong worker called' unless export.category == 'availabilities'
      next unless export.export_type == 'index'
      next if export.availability_generated_at?

      # Read before rendering: a change committed meanwhile advances the revision, so this workbook is never
      # offered as current, while the requested snapshot is still delivered (no retry loop on busy instances).
      revision = AvailabilityExportRevision.current
      content = Export.uncached { AvailabilitiesExportService.new.export_index }
      publish(export, revision, content)
    end
  end

  private

  def publish(export, revision, content)
    destination = export.file
    Tempfile.create(['availability-', '.xlsx'], File.dirname(destination), binmode: true) do |file|
      file.write(content)
      file.close
      File.rename(file.path, destination)
    end
    export.update!(availability_revision: revision, availability_generated_at: Time.current)
    NotificationCenter.call type: :notify_admin_export_complete, receiver: export.user, attached_object: export
  end
end
