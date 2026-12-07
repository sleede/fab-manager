# frozen_string_literal: true

require 'abstract_controller'
require 'action_controller'
require 'action_view'
require 'active_record'

# require any helpers
require './app/helpers/application_helper'

# Render all availabilities and their related objects as an Excel workbook.
class AvailabilitiesExportService
  def export_index
    availabilities = Availability.all.includes(:machines, :trainings, :spaces, :event, :slots)

    ApplicationController.render(
      template: 'exports/availabilities_index',
      locals: { availabilities: availabilities },
      handlers: [:axlsx],
      formats: [:xlsx]
    )
  end
end
