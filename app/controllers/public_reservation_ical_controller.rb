# frozen_string_literal: true

# Serve the same public reservation schedule to all calendar subscribers.
class PublicReservationIcalController < ApplicationController
  skip_before_action :verify_authenticity_token

  def type_ics
    cal = ReservationCalendarService.new(params).call
    no_store
    render plain: cal.to_ical, content_type: 'text/calendar'
  end
end
