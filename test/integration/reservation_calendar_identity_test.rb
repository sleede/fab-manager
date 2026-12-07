# frozen_string_literal: true

require 'test_helper'
require 'icalendar'

class ReservationCalendarIdentityTest < ActionDispatch::IntegrationTest
  setup do
    @start = 3.days.from_now.change(hour: 9)
    @member = statistic_profiles(:jdupont)
    @other_member = statistic_profiles(:pdurand)
  end

  test 'space bookings have distinct identities per link and keep them when moved or cancelled' do
    availability = availabilities('availability_18')
    space = availability.spaces.first!
    first_slot = create_slot(availability, @start)
    second_slot = create_slot(availability, @start + 1.hour)
    later_slot = create_slot(availability, @start + 2.hours)
    first = book(space, @member, first_slot, second_slot)
    second = book(space, @other_member, first_slot)

    original = feed(:space)
    assert_equal 3, original.size
    assert_equal 3, original.map(&:uid).uniq.size
    travel 1.minute do
      assert_equal original.map { |event| version(event) }.sort, feed(:space).map { |event| version(event) }.sort
    end

    travel 2.minutes do
      first.slots_reservations.find_by!(slot: second_slot).update!(slot: later_slot)
      moved = feed(:space).find { |event| event.dtstart.hour == 11 }
      old = original.find { |event| event.dtstart.hour == 10 }
      assert_revision old, moved
    end

    travel 3.minutes do
      second.slots_reservations.sole.update!(canceled_at: Time.current)
      cancelled = feed(:space).find { |event| event.status.to_s == 'CANCELLED' }
      assert_revision original.find { |event| event.uid == cancelled.uid }, cancelled
    end
  end

  test 'a replacement machine booking gets its own UID' do
    availability = availabilities('availability_3')
    machine = availability.machines.first!
    slot = create_slot(availability, @start)
    booking = book(machine, @member, slot).slots_reservations.sole
    original = feed(:machine).sole
    travel 1.minute do
      booking.update!(canceled_at: Time.current)
      book(machine, @other_member, slot)
      cancelled, replacement = feed(:machine).sort_by { |event| event.status.to_s }
      assert_revision original, cancelled
      assert_equal 'CANCELLED', cancelled.status.to_s
      assert_equal 'CONFIRMED', replacement.status.to_s
      assert_not_equal cancelled.uid, replacement.uid
    end
  end

  test 'simultaneous training sessions have distinct UIDs and participant removal advances the same session' do
    training = Training.first!
    first_slot, second_slot = Array.new(2) do
      availability = Availability.create!(available_type: 'training', trainings: [training], nb_total_places: 8,
                                          start_at: @start, end_at: @start + 1.hour)
      create_slot(availability, @start)
    end
    book(training, @member, first_slot)
    first_session = feed(:training).sole

    travel 1.minute do
      book(training, @other_member, second_slot)
      assert_equal 2, feed(:training).map(&:uid).uniq.size
    end

    joined = nil
    updated = nil
    late_slot = create_slot(first_slot.availability, @start + 30.minutes)
    travel 2.minutes do
      joined = book(training, @other_member, late_slot)
      updated = feed(:training).find { |event| event.uid == first_session.uid }
      assert_revision first_session, updated
    end
    after_removal = nil
    travel 3.minutes do
      joined.destroy!
      after_removal = feed(:training).find { |event| event.uid == first_session.uid }
      assert_revision updated, after_removal
      assert_equal first_session.dtend, after_removal.dtend
    end
    travel 4.minutes do
      late_slot.destroy!
      after_slot_removal = feed(:training).find { |event| event.uid == first_session.uid }
      assert_revision after_removal, after_slot_removal
    end
  end

  test 'event identity survives seat changes, moves and removal of the newest booking' do
    resource = events('event_1')
    slot = create_slot(resource.availability, @start)
    later_slot = create_slot(resource.availability, @start + 1.hour)
    reservation = book(resource, @member, slot)
    ticket = reservation.tickets.create!(event_price_category: event_price_categories(:one), booked: 1)
    original = feed(:event).sole
    revised = nil
    travel 1.minute do
      ticket.update!(booked: 2)
      revised = feed(:event).sole
      assert_revision original, revised
      assert_not_equal original.description, revised.description
    end
    travel 2.minutes do
      reservation.slots_reservations.sole.update!(slot: later_slot)
      moved = feed(:event).sole
      assert_revision revised, moved
      assert_not_equal revised.dtstart, moved.dtstart
    end
    newest = nil
    before_removal = nil
    travel 3.minutes do
      newest = book(resource, @other_member, later_slot)
      before_removal = feed(:event).sole
    end
    travel 4.minutes do
      newest.destroy!
      assert_revision before_removal, feed(:event).sole
    end
  end

  test 'a booked slot moved to another session advances the session it left' do
    training = Training.first!
    left_session, joined_session = Array.new(2) do
      Availability.create!(available_type: 'training', trainings: [training], nb_total_places: 8,
                           start_at: @start, end_at: @start + 2.hours)
    end
    create_slot(left_session, @start).tap { |slot| book(training, @member, slot) }
    moved = create_slot(left_session, @start + 1.hour).tap { |slot| book(training, @other_member, slot) }
    original = feed(:training).sole

    travel 1.minute do
      moved.update!(availability: joined_session)
      events = feed(:training)
      assert_equal 2, events.map(&:uid).uniq.size
      remaining = events.find { |event| event.uid == original.uid }
      assert_revision original, remaining
      assert_not_equal original.dtend, remaining.dtend
    end
  end

  private

  def create_slot(availability, start_at)
    availability.slots.create!(start_at: start_at, end_at: start_at + 1.hour)
  end

  def book(resource, member, *slots)
    Reservation.create!(reservable: resource, statistic_profile: member,
                        slots_reservations_attributes: slots.map { |slot| { slot_id: slot.id } },
                        nb_reserve_places: resource.is_a?(Event) ? 1 : nil)
  end

  def feed(type)
    get "/ical/reservations/#{type}"
    assert_response :success
    Icalendar::Calendar.parse(response.body).sole.events
  end

  def version(event)
    [event.uid.to_s, event.sequence.to_i, event.last_modified.to_s, event.dtstamp.to_s]
  end

  def assert_revision(previous, current)
    assert_not_nil previous
    assert_not_nil current
    assert_equal previous.uid, current.uid
    assert_operator current.sequence.to_i, :>, previous.sequence.to_i
    assert_operator current.last_modified.to_time, :>, previous.last_modified.to_time
  end
end
