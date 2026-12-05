# frozen_string_literal: true

# asynchronously export the statistics to an excel file and send the result by email
class StatisticsExportWorker
  include Sidekiq::Worker

  def perform(export_id)
    export = Export.find_by(id: export_id)
    # A member deletion revokes pending statistics requests.
    return unless export

    raise SecurityError, 'Not allowed to export' unless export.user.admin?

    raise KeyError, 'Wrong worker called' unless export.category == 'statistics'

    service = StatisticsExportService.new
    method_name = "export_#{export.export_type}"

    unless %w[account event machine project subscription training space order global].include?(export.export_type) &&
           service.respond_to?(method_name)
      raise TypeError("Invalid statistics export type #{export.export_type}")
    end

    service.public_send(method_name, export)

    Export.transaction do
      # A member deletion committed while rendering revoked the request: drop the file it can no longer reach.
      current = Export.lock.find_by(id: export_id)
      next FileUtils.rm_f(export.file) unless current

      NotificationCenter.call type: :notify_admin_export_complete,
                              receiver: current.user,
                              attached_object: current
    end
  end
end
