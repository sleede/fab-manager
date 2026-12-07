# frozen_string_literal: true

# Service class for generating iCalendar files for reservations by type
class ReservationCalendarService
  require 'icalendar'
  require 'icalendar/tzinfo'

  ALLOWED_TYPES = %w[Machine Training Event Space].freeze
  SEQUENCE_EPOCH = Time.utc(2000).to_i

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
      resource = reservation.reservable
      reservation.slots_reservations.each do |booking|
        slot = booking.slot
        cal.event do |e|
          set_slot_times(e, slot.start_at, slot.end_at)
          e.summary = resource.name
          e.uid     = "#{reservable_type}-booking-#{booking.id}@fabmanager"
          e.status  = booking.canceled_at ? 'CANCELLED' : 'CONFIRMED'
          set_revision(e, reservation.updated_at, resource.updated_at, slot.updated_at, booking.canceled_at)
        end
      end
    end
  end

  # Each availability schedules a session of a training. A reservation can book slots in more than one session.
  def training_sessions
    Training.joins(reservations: { slots_reservations: { slot: :availability } })
            .group('trainings.id', 'slots.availability_id')
            .having('MAX(slots.start_at) >= ?', Time.current)
            .select(<<~SQL.squish)
              trainings.id AS training_id, trainings.name, slots.availability_id,
              MIN(slots.start_at) AS session_start, MAX(slots.end_at) AS session_end,
              BOOL_OR(slots_reservations.canceled_at IS NULL) AS confirmed,
              GREATEST(trainings.updated_at, MAX(availabilities.updated_at),
                       (SELECT MAX(session_slots.updated_at) FROM slots AS session_slots
                        WHERE session_slots.availability_id = slots.availability_id),
                       MAX(reservations.updated_at), MAX(slots_reservations.canceled_at)) AS last_change
            SQL
            .order('session_start, trainings.id, slots.availability_id')
  end

  def training_icalendar_event(cal)
    training_sessions.each do |session|
      cal.event do |e|
        set_slot_times(e, session.session_start, session.session_end)
        e.summary = session.name
        e.uid     = "#{reservable_type}-session-#{session.training_id}-#{session.availability_id}@fabmanager"
        e.status  = session.confirmed ? 'CONFIRMED' : 'CANCELLED'
        set_revision(e, session.last_change&.in_time_zone)
      end
    end
  end

  def event_icalendar_event(cal)
    reservations_grouped = load_reservations.group_by(&:reservable_id)
    reservations_grouped.each_value do |reservations|
      reservation = reservations.first
      resource = reservation.reservable
      reservations_not_canceled = Reservation.where(id: reservations).includes(:slots_reservations)
                                             .where(slots_reservations: { canceled_at: nil })
      cal.event do |e|
        set_slot_times(e, reservation.slots.first.start_at, reservation.slots.last.end_at)
        e.summary     = resource.title
        e.description = "#{I18n.t('statistics.tickets_number')}: #{reservations_not_canceled.sum(&:total_booked_seats)}"
        e.uid         = "#{reservable_type}-#{resource.id}@fabmanager"
        e.status      = reservations_not_canceled.present? ? 'CONFIRMED' : 'CANCELLED'
        set_revision(e, event_revision(resource, reservations))
      end
    end
  end

  def event_revision(resource, reservations)
    availability = resource.availability
    [resource.updated_at, availability&.updated_at, availability&.slots&.maximum(:updated_at),
     reservations.filter_map(&:updated_at).max,
     reservations.flat_map(&:slots_reservations).filter_map(&:canceled_at).max].compact.max
  end

  def set_slot_times(event, start_at, end_at)
    # Local wall times must reference the VTIMEZONE included in this feed.
    params = { 'tzid' => Time.zone.tzinfo.identifier }
    event.dtstart = Icalendar::Values::DateTime.new(start_at.in_time_zone, params)
    event.dtend = Icalendar::Values::DateTime.new(end_at.in_time_zone, params) if end_at
  end

  def set_revision(event, *timestamps)
    modified_at = timestamps.compact.max&.utc
    return unless modified_at

    # Use seconds from a fixed epoch to fit the iCalendar integer range.
    event.sequence = (modified_at.to_i - SEQUENCE_EPOCH).clamp(0, 2_147_483_647)
    event.last_modified = modified_at
    event.dtstamp = modified_at
  end
end
