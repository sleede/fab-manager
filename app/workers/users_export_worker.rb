# frozen_string_literal: true

require 'tempfile'

# Generate a personal workbook and notify the requesting administrator when it is available.
class UsersExportWorker
  include Sidekiq::Worker

  def perform(export_id)
    export = Export.find_by(id: export_id)
    return unless export

    raise SecurityError, 'Not allowed to export' unless export.user.admin?
    raise KeyError, 'Wrong worker called' unless export.category == 'users'
    return unless Export::MEMBER_EXPORT_TYPES.include?(export.export_type)

    content = UsersExportService.new.public_send("export_#{export.export_type}")
    Export.transaction do
      # Deletion can revoke the request while its workbook is rendering.
      current = Export.lock.find_by(id: export_id)
      next unless current

      publish(current, content)
      NotificationCenter.call type: :notify_admin_export_complete, receiver: current.user, attached_object: current
    end
  end

  private

  def publish(export, content)
    destination = export.file
    Tempfile.create(['users-', '.xlsx'], File.dirname(destination), binmode: true) do |file|
      file.write(content)
      file.close
      File.rename(file.path, destination)
    end
  end
end
