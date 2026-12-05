# frozen_string_literal: true

# Service class for generating iCalendar files for reservations by type
class ReservationCalendarService
  require 'icalendar'
  require 'icalendar/tzinfo'

  ALLOWED_TYPES = %w[Machine Training Event Space].freeze

  def initialize(params)
    @params = params
    @reservable_type = validate_reservable_type
  end

  def call
    cal = Icalendar::Calendar.new
    cal.add_timezone Time.zone.tzinfo.ical_timezone Time.zone.now
    cal.x_wr_calname = "FabManager #{reservable_type} Reservations"
    build_icalendar(cal)
  end

  private

  attr_reader :reservable_type

  def validate_reservable_type
    type = @params[:reservable_type]&.capitalize
    raise ArgumentError, "Invalid reservable type. Allowed types: #{ALLOWED_TYPES.join(', ')}" unless ALLOWED_TYPES.include?(type)

    type
  end

  def build_icalendar(cal)
    case reservable_type
    when 'Machine', 'Space'
      slot_icalendar_event(cal)
    when 'Training'
      training_icalendar_event(cal)
    when 'Event'
      event_icalendar_event(cal)
    end
    cal
  end

  def load_reservations
    Reservation.includes(:slots, :slots_reservations)
               .where(reservable_type: reservable_type)
               # .where(slots_reservations: { canceled_at: nil })
               .where('slots.start_at >= ?', Time.current)
               .order('slots.start_at')
  end

  def slot_icalendar_event(cal)
    reservations = load_reservations

    reservations.find_each do |reservation|
      reservation.slots_reservations.each do |slots_reservation|
        cal.event do |e|
          e.dtstart     = slots_reservation.slot.start_at
          e.dtend       = slots_reservation.slot.end_at
          e.summary     = slots_reservation.reservation.reservable.name
          e.uid         = "#{reservable_type}-#{slots_reservation.reservation.reservable.id}-#{slots_reservation.slot.start_at.to_i}@fabmanager"
          e.status      = slots_reservation.canceled_at ? 'CANCELLED' : 'CONFIRMED'
          e.sequence    = slots_reservation.reservation.updated_at.to_i
          e.last_modified = slots_reservation.reservation.updated_at
        end
      end
    end
  end

  # Each availability schedules a session of a training. A reservation can book slots in more than one session.
  def training_sessions
    Training.joins(reservations: { slots_reservations: :slot })
            .group('trainings.id', 'slots.availability_id')
            .having('MAX(slots.start_at) >= ?', Time.current)
            .select(<<~SQL.squish)
              trainings.id AS training_id, trainings.name, slots.availability_id,
              MIN(slots.start_at) AS session_start, MAX(slots.end_at) AS session_end,
              BOOL_OR(slots_reservations.canceled_at IS NULL) AS confirmed,
              COUNT(DISTINCT reservations.id) AS reservation_count, MAX(reservations.updated_at) AS last_change
            SQL
            .order('session_start, trainings.id, slots.availability_id')
  end

  def training_icalendar_event(cal)
    training_sessions.each do |session|
      start_at = session.session_start.in_time_zone
      cal.event do |e|
        e.dtstart       = start_at
        e.dtend         = session.session_end&.in_time_zone
        e.summary       = session.name
        e.uid           = "#{reservable_type}-#{session.training_id}-#{start_at.to_i}@fabmanager"
        e.status        = session.confirmed ? 'CONFIRMED' : 'CANCELLED'
        e.sequence      = session.reservation_count
        e.last_modified = session.last_change&.in_time_zone
      end
    end
  end

  def event_icalendar_event(cal)
    reservations_grouped = load_reservations.group_by(&:reservable_id)
    reservations_grouped.each_value do |reservations|
      reservation = reservations.first
      reservations_not_canceled = Reservation.where(id: reservations).includes(:slots_reservations)
                                             .where(slots_reservations: { canceled_at: nil })
      cal.event do |e|
        e.dtstart     = reservation.slots.first.start_at
        e.dtend       = reservation.slots.last.end_at
        e.summary     = reservation.reservable.title
        e.description = "#{I18n.t('statistics.tickets_number')}: #{reservations_not_canceled.sum(&:total_booked_seats)}"
        e.uid         = "#{reservable_type}-#{reservation.reservable_id}-#{reservation.slots.first.start_at.to_i}@fabmanager"
        e.status      = reservations_not_canceled.present? ? 'CONFIRMED' : 'CANCELLED'
        e.sequence    = reservations.size
        e.last_modified = reservations.last.updated_at
      end
    end
  end
end
