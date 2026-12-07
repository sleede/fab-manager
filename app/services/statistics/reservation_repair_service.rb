# frozen_string_literal: true

# Repair older cancellations from surviving records without guessing historical reporting dimensions.
class Statistics::ReservationRepairService
  BUILDER = Statistics::Builders::ReservationsBuilderService
  DIMENSIONS = %i[subType name gender age group groupName].freeze

  def self.run(reservation_id: nil, apply: false, output: $stdout)
    candidates = Reservation.where(id: SlotsReservation.where.not(canceled_at: nil).select(:reservation_id))
    candidates = candidates.where(id: reservation_id) if reservation_id
    candidates.find_each do |reservation|
      reservation.with_lock do
        new(reservation).repair(apply, output)
      end
    end
  end

  def initialize(reservation)
    @reservation = reservation
    @model = BUILDER::MODELS[reservation.reservable_type]
  end

  def repair(apply, output)
    reason = missing_evidence
    return output.puts("skip #{@reservation.id}: #{reason}") if reason

    documents = planned_documents(apply)
    return output.puts("skip #{@reservation.id}: conflicting historical documents") unless documents

    if apply
      BUILDER.replace(@reservation, documents)
      @reservation.update_column(:statistics_pending, nil) if @reservation.statistics_pending? # rubocop:disable Rails/SkipsModelValidations
    end
    detail = documents.map { |doc| "#{doc[:type]}=#{doc[:stat]}, ca=#{doc[:ca]}" }.join(' / ')
    output.puts("#{apply ? 'repaired' : 'would repair'} #{@reservation.id}: #{documents.empty? ? 'remove booking and hour' : detail}")
  end

  private

  def planned_documents(apply)
    return [] unless @reservation.slots_reservations.exists?(canceled_at: nil)

    BUILDER.refresh(@model) if apply
    dimensions = historical_dimensions
    BUILDER.documents(@reservation, dimensions) if dimensions
  end

  def missing_evidence
    return 'unknown resource type' unless @model
    return 'missing slot' if @reservation.slots_reservations.where.missing(:slot).exists?
    return if @reservation.slots_reservations.where(canceled_at: nil).none?
    unless @reservation.reservable && @reservation.statistic_profile && @reservation.created_at
      return 'missing resource, profile or booking date'
    end
    return 'missing slot times' unless Statistics::FetcherService.active_slots(@reservation).all? { |slot| valid_times?(slot) }
    return 'missing event category' if @reservation.reservable_type == 'Event' && !@reservation.reservable.category

    invoice_issue
  end

  def invoice_issue
    original = Invoice.only_invoice.where(id: @reservation.invoice_items.select(:invoice_id)).limit(2).to_a
    return 'missing or ambiguous original invoice' unless original.one?

    other_items = original.first.invoice_items.reject { |item| item.object_type == 'Subscription' || item.object == @reservation }
    'shared invoice, historical allocation unknown' if other_items.any?
  end

  def valid_times?(slot)
    slot.start_at && slot.end_at && slot.end_at > slot.start_at
  end

  def historical_dimensions
    fields = DIMENSIONS
    fields += %i[eventTheme ageRange] if @reservation.reservable_type == 'Event'
    response = Elasticsearch::Model.client.search(
      index: @model.index_name, type: @model.document_type,
      body: { query: { term: { reservationId: @reservation.id } }, size: 100, _source: fields }
    )
    raise 'Incomplete historical statistics search' if response['timed_out'] || response.fetch('_shards').fetch('failed').positive?

    hits = response.fetch('hits')
    sources = hits.fetch('hits').map { |hit| fields.index_with { |field| hit.fetch('_source')[field.to_s] } }.uniq
    return if hits.fetch('total') > 100 || sources.size > 1

    # With no surviving ES snapshot, today's name, group or age cannot stand in for the old values.
    sources.first || fields.index_with(nil)
  end
end
