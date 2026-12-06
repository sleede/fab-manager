# frozen_string_literal: true

# Real reservations, invoices and typed Elasticsearch hits for the reservation statistics tests.
module ReservationStatisticsHelper
  private

  def create_statistics_reservation(resource, day, durations)
    availability = resource.is_a?(Event) ? resource.availability : resource.availabilities.first!
    slots = durations.map do |hours|
      start_at = day + hours.days
      availability.slots.create!(start_at: start_at, end_at: start_at + hours.hours)
    end
    reservation = Reservation.create!(reservable: resource, statistic_profile: statistic_profiles(:pdurand), created_at: day,
                                      nb_reserve_places: resource.is_a?(Event) ? 3 : nil,
                                      slots_reservations_attributes: slots.map { |slot| { slot_id: slot.id } })
    # Database IDs restart with each schema load while a developer's Elasticsearch index persists.
    model = Statistics::Builders::ReservationsBuilderService::MODELS.fetch(resource.class.name)
    remove_statistics([[model, { term: { reservationId: reservation.id } }]])
    reservation
  end

  def hits(reservation)
    client = Elasticsearch::Model.client
    client.indices.refresh(index: 'stats')
    response = client.search(index: 'stats', type: reservation.reservable_type.downcase,
                             body: { query: { term: { reservationId: reservation.id } } })
    response.fetch('hits').fetch('hits').sort_by { |hit| hit.fetch('_source').fetch('type') }
  end

  def documents(reservation = @reservation)
    hits(reservation).pluck('_source')
  end

  # Two slots on @day; teardown removes the documents listed in @targets.
  def reserve(resource)
    reservation = create_statistics_reservation(resource, @day, [1, 2])
    model = Statistics::Builders::ReservationsBuilderService::MODELS.fetch(resource.class.name)
    @targets << [model, { term: { reservationId: reservation.id } }]
    reservation
  end

  def remove_statistics(targets)
    client = Elasticsearch::Model.client
    targets.each do |model, query|
      client.indices.refresh(index: model.index_name)
      client.delete_by_query(index: model.index_name, type: model.document_type, refresh: true, body: { query: query })
    end
  end

  # The original invoice of the reservation, with an optional line for another object.
  def issue_invoice(other = nil, reservation: @reservation)
    profile = reservation.user.invoicing_profile
    invoice = Invoice.new(invoicing_profile: profile, operator_profile: profile, statistic_profile: reservation.statistic_profile,
                          payment_method: 'cash', total: other ? 7500 : 6500)
    [2500, 4000].each { |amount| invoice.invoice_items.build(object: reservation, amount: amount, description: 'Booked slot') }
    invoice.invoice_items.build(object: other, amount: 1000, description: 'Other line') if other
    invoice.invoice_items.first.main = true
    invoice.save!
    invoice
  end
end
