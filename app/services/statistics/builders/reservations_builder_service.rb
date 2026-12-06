# frozen_string_literal: true

# Generate the booking and hour indicators for each reservation.
class Statistics::Builders::ReservationsBuilderService
  include Statistics::Concerns::HelpersConcern

  MODELS = { 'Machine' => Stats::Machine, 'Space' => Stats::Space, 'Training' => Stats::Training, 'Event' => Stats::Event }.freeze

  class << self
    def build(options = default_options)
      period = options.fetch(:start_date)..options.fetch(:end_date)
      Reservation.where(reservable_type: MODELS.keys, created_at: period).find_each do |reservation|
        reservation.with_lock { write(documents(reservation)) if reservation.reservable }
      end
    end

    # Called under the reservation row lock. Old reports used random Elasticsearch IDs.
    def replace(reservation, records = documents(reservation))
      model = MODELS.fetch(reservation.reservable_type)
      ids = write(records)
      client = Elasticsearch::Model.client
      refresh(model)
      query = { filter: { term: { reservationId: reservation.id } } }
      query[:must_not] = { ids: { values: ids } } if ids.any?
      result = client.delete_by_query(index: model.index_name, type: model.document_type, refresh: true,
                                      body: { query: { bool: query } })
      raise "Incomplete statistics cleanup for reservation #{reservation.id}" if result['timed_out'] || result.fetch('failures').any?
    end

    def refresh(model)
      result = Elasticsearch::Model.client.indices.refresh(index: model.index_name)
      raise "Incomplete refresh of #{model.index_name}" if result.fetch('_shards').fetch('failed').positive?
    end

    def documents(reservation, historical_attributes = {})
      slots = Statistics::FetcherService.active_slots(reservation)
      return [] if slots.empty?
      raise ActiveRecord::RecordNotFound, "Missing resource for reservation #{reservation.id}" unless reservation.reservable

      category = reservation.reservable_type
      attributes = Statistics::FetcherService.reservation_attributes(reservation, slots).merge(historical_attributes)
      booking = category == 'Event' ? reservation.nb_reserve_places.to_i + reservation.tickets.sum(:booked) : 1
      hours = if %w[Training Event].include?(category)
                slots.sum { |slot| difference_in_hours(slot.start_at, slot.end_at) }
              else
                slots.sum { |slot| slot.duration.to_i } / 3600.0
              end
      last_change = reservation.slots_reservations.maximum(:canceled_at) || reservation.updated_at
      timestamps = { created_at: reservation.created_at, updated_at: last_change }
      { 'booking' => booking, 'hour' => hours }.map do |type, value|
        MODELS.fetch(category).new(attributes.merge(timestamps).merge(type: type, stat: value))
      end
    end

    private

    def write(records)
      records.map do |stat|
        id = "reservation-#{stat[:reservationId]}-#{stat[:type]}"
        Elasticsearch::Model.client.index(index: stat.class.index_name, type: stat.class.document_type, id: id, body: stat.attributes)
        id
      end
    end
  end
end
