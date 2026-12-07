# frozen_string_literal: true

require 'test_helper'
require 'icalendar'

class PublicReservationIcalTest < ActionDispatch::IntegrationTest
  setup do
    @members = [users(:user2), users(:user3)]
    private_values = @members.flat_map do |member|
      [member.profile.first_name, member.profile.last_name, member.username, member.email, member.profile.phone]
    end
    @member_data = Regexp.union((private_values + %w[PrivateBookingMessage PrivateGuestName]).map(&:downcase))
  end

  %w[machine space training event].each do |type|
    test "anonymous #{type} feed preserves the schedule and hides member data through cancellation" do
      reservations = book_pair(type)
      path = "/ical/reservations/#{type}"
      get path
      events = public_events(response)
      assert_schedule(events, reservations)
      assert_equal ['CONFIRMED'], events.map { |event| event.status.to_s }.uniq
      assert_equal "#{I18n.t('statistics.tickets_number')}: 5", events.sole.description.to_s if type == 'event'

      reservations.first.slots_reservations.first.update!(canceled_at: Time.current)
      get path
      events = public_events(response)
      assert_schedule(events, reservations)
      if %w[event training].include?(type)
        assert_equal 'CONFIRMED', events.sole.status.to_s
      else
        assert_equal %w[CANCELLED CONFIRMED], events.map { |event| event.status.to_s }.sort
      end
      assert_equal "#{I18n.t('statistics.tickets_number')}: 2", events.sole.description.to_s if type == 'event'

      reservations.last.slots_reservations.first.update!(canceled_at: Time.current)
      get path
      events = public_events(response)
      assert_schedule(events, reservations)
      assert_equal ['CANCELLED'], events.map { |event| event.status.to_s }.uniq
      assert_equal "#{I18n.t('statistics.tickets_number')}: 0", events.sole.description.to_s if type == 'event'
    end
  end

  test 'anonymous subscribers revalidating a previously identifying calendar get the public representation' do
    freeze_time do
      reservations = book_pair('event')
      path = '/ical/reservations/event'
      login_as(users(:user1), scope: :user)
      get path
      events = public_events(response)

      # Model an existing client's validator for the same bookings rendered with the old description.
      legacy = Icalendar::Calendar.parse(response.body).sole
      legacy.events.sole.description = reservations.map { |r| "#{r.user.profile.full_name} (#{r.total_booked_seats} places)" }.join('\\n')
      legacy_etag = Rack::ETag.new(->(_env) { [200, {}, [legacy.to_ical]] }).call({})[1].fetch('ETag')

      client = open_session
      client.get path, headers: { 'If-None-Match' => legacy_etag }
      updated = public_events(client.response)
      assert_equal events.sole.uid.to_s, updated.sole.uid.to_s
      assert_equal events.sole.description.to_s, updated.sole.description.to_s
    end
  end

  private

  def book_pair(type)
    availability = availabilities({ 'machine' => 'availability_3', 'space' => 'availability_18',
                                    'training' => 'availability_1', 'event' => 'availability_9' }.fetch(type))
    resource = case type
               when 'machine' then availability.machines.first!
               when 'space' then availability.spaces.first!
               when 'training' then availability.trainings.first!
               when 'event' then availability.event
               end
    start_at = 3.days.from_now.change(hour: 10)
    slot = Slot.create!(availability: availability, start_at: start_at, end_at: start_at + 1.hour)
    @members.map.with_index do |member, index|
      if type == 'machine' && index.positive?
        slot = Slot.create!(availability: availability, start_at: start_at + 1.hour, end_at: start_at + 2.hours)
      end
      reservation = Reservation.create!(reservable: resource, statistic_profile: member.statistic_profile,
                                        slots_reservations_attributes: [{ slot_id: slot.id }], message: 'PrivateBookingMessage',
                                        nb_reserve_places: type == 'event' ? index + 1 : nil)
      if type == 'event' && index.zero?
        reservation.tickets.create!(event_price_category: event_price_categories(:one), booked: 2)
        reservation.booking_users.create!(booked: member, name: 'PrivateGuestName')
      end
      reservation.reload
    end
  end

  def public_events(result)
    assert_equal 200, result.status
    calendar = Icalendar::Calendar.parse(result.body).sole
    assert_not_empty calendar.events
    # Unfold both forms to cover nested components, property parameters and unknown properties.
    [result.body, calendar.to_ical].each do |ics|
      unfolded = ics.gsub(/\r?\n[ \t]/, '').downcase
      assert_no_match @member_data, unfolded
    end
    calendar.events.each do |event|
      [event.dtstart, event.dtend].each do |instant|
        assert_equal [Time.zone.tzinfo.identifier], instant.ical_params['tzid']
      end
      assert_empty event.attendee
      assert_nil event.organizer
      assert_nil event.url
      assert_empty event.custom_properties
    end
    assert_equal 'text/calendar', result.media_type
    assert_includes result.headers.fetch('Cache-Control').split(/,\s*/), 'no-store'
    calendar.events
  end

  def assert_schedule(events, reservations)
    resource = reservations.first.reservable
    assert_equal [resource.is_a?(Event) ? resource.title : resource.name], events.map { |event| event.summary.to_s }.uniq
    expected = reservations.flat_map(&:slots).map { |slot| [slot.start_at.strftime('%F %T'), slot.end_at.strftime('%F %T')] }
    actual = events.map { |event| [event.dtstart.strftime('%F %T'), event.dtend.strftime('%F %T')] }
    assert_equal expected.uniq.sort, actual.uniq.sort
    # A subscriber in another time zone must obtain the booked instants.
    instants = events.map { |event| [event.dtstart.to_i, event.dtend.to_i] }
    assert_equal reservations.flat_map(&:slots).map { |slot| [slot.start_at.to_i, slot.end_at.to_i] }.uniq.sort, instants.uniq.sort
  end
end
