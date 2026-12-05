# frozen_string_literal: true

require 'test_helper'
require 'icalendar'

class TrainingCalendarSessionsTest < ActionDispatch::IntegrationTest
  setup do
    @training = Training.first!
    @morning = 3.days.from_now.change(hour: 9)
    @member = statistic_profiles(:jdupont)
    @other_member = statistic_profiles(:pdurand)
  end

  test 'separate availabilities of one training remain separate on the same day and on another date' do
    first = session_slot(@morning)
    concurrent = session_slot(@morning, duration: 2.hours)
    next_week = session_slot(@morning + 7.days)
    reservation = reserve(@member, next_week, first)
    reserve(@other_member, concurrent)

    assert_sessions [first], [concurrent], [next_week]
    reservation.slots_reservations.find_by!(slot: first).update!(canceled_at: Time.current)
    assert_sessions [first], [concurrent], [next_week], cancelled: [first]
  end

  test 'participants and multiple booked slots of one availability produce one session through cancellation' do
    first = session_slot(@morning, duration: 3.hours)
    last = first.availability.slots.create!(start_at: @morning + 4.hours, end_at: @morning + 5.hours)
    first.availability.update!(end_at: last.end_at)
    first_participant = reserve(@member, first)
    second_participant = reserve(@other_member, last)

    assert_sessions [first, last]
    first_participant.slots_reservations.sole.update!(canceled_at: Time.current)
    assert_sessions [first, last]
    second_participant.slots_reservations.sole.update!(canceled_at: Time.current)
    assert_sessions [first, last], cancelled: [first]
  end

  test 'a session with another upcoming slot keeps its original start and excludes completed sessions' do
    first = session_slot(@morning)
    last = first.availability.slots.create!(start_at: @morning + 2.hours, end_at: @morning + 3.hours)
    first.availability.update!(end_at: last.end_at)
    reserve(@member, first, last)
    reserve(@other_member, session_slot(@morning - 1.day))

    travel_to(@morning + 90.minutes) { assert_sessions [first, last] }
    travel_to(last.end_at + 1.minute) { assert_sessions }
  end

  test 'bookings of different trainings sharing an availability keep their own status' do
    slot = session_slot(@morning)
    other_training = Training.where.not(id: @training.id).first!
    slot.availability.trainings << other_training
    reserve(@member, slot)
    booking = reserve(@other_member, slot, training: other_training).slots_reservations.sole
    booking.update!(canceled_at: Time.current)

    events = training_events
    assert_equal [[@training.name, 'CONFIRMED'], [other_training.name, 'CANCELLED']].sort,
                 events.map { |event| [event.summary.to_s, event.status.to_s] }.sort
  end

  test 'an unbooked training availability yields an empty public calendar' do
    session_slot(@morning)
    assert_sessions
  end

  private

  def session_slot(start_at, duration: 1.hour)
    availability = Availability.create!(available_type: 'training', trainings: [@training], nb_total_places: 8,
                                        start_at: start_at, end_at: start_at + duration)
    availability.slots.create!(start_at: start_at, end_at: start_at + duration)
  end

  def reserve(profile, *slots, training: @training)
    Reservation.create!(reservable: training, statistic_profile: profile,
                        slots_reservations_attributes: slots.map { |slot| { slot_id: slot.id } })
  end

  def training_events
    get '/ical/reservations/training'
    assert_response :success
    assert_equal 'text/calendar', response.media_type
    Icalendar::Calendar.parse(response.body).sole.events
  end

  def assert_sessions(*sessions, cancelled: [])
    expected = sessions.map do |slots|
      [@training.name, slots.first.start_at.strftime('%F %T'), slots.last.end_at.strftime('%F %T'),
       cancelled.include?(slots.first) ? 'CANCELLED' : 'CONFIRMED']
    end
    actual = training_events.map do |event|
      [event.summary.to_s, event.dtstart.strftime('%F %T'), event.dtend.strftime('%F %T'), event.status.to_s]
    end
    assert_equal expected.sort, actual.sort
  end
end
