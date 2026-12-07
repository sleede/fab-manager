# frozen_string_literal: true

require 'test_helper'
require 'helpers/reservation_statistics_helper'

class ReservationRepairTest < ActiveSupport::TestCase
  include ReservationStatisticsHelper

  setup do
    @client = Elasticsearch::Model.client
    @day = Time.zone.local(2020, 2, 1, 9)
    @targets = []
    @reservation = reserve(Machine.first!)
  end

  teardown do
    remove_statistics(@targets)
  end

  test 'historical repair previews, recovers a missing pair, and skips ambiguous sources' do
    first = @reservation.slots_reservations.first
    first.update_column(:canceled_at, Time.current) # rubocop:disable Rails/SkipsModelValidations -- Pre-upgrade row.
    assert_match(/skip .*original invoice/, repair(apply: true))
    assert_empty documents
    issue_invoice
    assert_match(%r{would repair .*booking=1\.0, ca=65\.0 / hour=2\.0, ca=65\.0}, repair(apply: false))
    assert_empty documents
    assert_match(/repaired/, repair(apply: true))
    first_ids = hits(@reservation).pluck('_id')
    assert_equal [1, 2], documents.pluck('stat')
    assert_equal [65, 65], documents.pluck('ca')
    assert_nil documents.first['age']
    assert_nil documents.first['groupName']
    assert_match(/repaired/, repair(apply: true))
    assert_equal first_ids, hits(@reservation).pluck('_id')
  end

  test 'historical repair keeps surviving dimensions and refuses contradictory snapshots' do
    issue_invoice
    @reservation.slots_reservations.first.update_column(:canceled_at, Time.current) # rubocop:disable Rails/SkipsModelValidations -- Pre-upgrade row.
    legacy = { date: @day.to_date, reservationId: @reservation.id, age: 41, groupName: 'Former group', name: 'Former machine' }
    @client.index(index: 'stats', type: 'machine', id: 'legacy-a', body: legacy.merge(type: 'booking'), refresh: true)
    @client.index(index: 'stats', type: 'machine', id: 'legacy-b', body: legacy.merge(type: 'hour', age: 53), refresh: true)
    assert_match(/skip .*conflicting historical documents/, repair(apply: true))
    assert_equal %w[legacy-a legacy-b], hits(@reservation).pluck('_id')

    @client.delete(index: 'stats', type: 'machine', id: 'legacy-b', refresh: true)
    assert_match(/repaired/, repair(apply: true))
    assert_equal [41, 41], documents.pluck('age')
    assert_equal ['Former group', 'Former group'], documents.pluck('groupName')
    assert_equal ['Former machine', 'Former machine'], documents.pluck('name')
    assert_equal [1, 2], documents.pluck('stat')
  end

  test 'historical repair ignores subscription lines but refuses an invoice shared with another booking' do
    issue_invoice(Subscription.first!)
    @reservation.slots_reservations.first.update_column(:canceled_at, Time.current) # rubocop:disable Rails/SkipsModelValidations -- Pre-upgrade row.
    assert_match(%r{would repair .*booking=1\.0, ca=65\.0 / hour=2\.0, ca=65\.0}, repair(apply: false))

    shared = reserve(Machine.first!)
    shared.slots_reservations.first.update_column(:canceled_at, Time.current) # rubocop:disable Rails/SkipsModelValidations -- Pre-upgrade row.
    issue_invoice(@reservation, reservation: shared)
    assert_match(/skip .*shared invoice/, repair(apply: true, reservation: shared))
    assert_empty documents(shared)
  end

  private

  def repair(apply:, reservation: @reservation)
    output = StringIO.new
    Statistics::ReservationRepairService.run(reservation_id: reservation.id, apply: apply, output: output)
    output.string
  end
end
