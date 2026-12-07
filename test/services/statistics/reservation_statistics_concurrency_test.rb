# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'
require 'timeout'
require 'helpers/reservation_statistics_helper'

class ReservationStatisticsConcurrencyTest < ActiveSupport::TestCase
  include ReservationStatisticsHelper

  # Separate PostgreSQL sessions must observe real commit boundaries.
  self.use_transactional_tests = false

  test 'overlapping cancellations and an earlier job converge on the committed surviving slot' do
    ReservationStatisticsWorker.clear
    day = Time.zone.local(2020, 7, 1, 9)
    reservation = create_statistics_reservation(Machine.first!, day, [1, 2, 3])
    slots = reservation.slots.to_a
    first, second, = reservation.slots_reservations.order(:id)
    client = Elasticsearch::Model.client
    query = { term: { reservationId: reservation.id } }
    builder = Statistics::Builders::ReservationsBuilderService
    builder.build(start_date: day, end_date: day)
    assert_equal [1, 6], measures(reservation)
    threads = []
    ready = Queue.new
    Reservation.transaction do
      assert SlotsReservationsService.cancel(first)
      operations = [-> { SlotsReservationsService.cancel(SlotsReservation.find(second.id)) },
                    -> { SlotsReservationsService.cancel(SlotsReservation.find(first.id)) },
                    -> { ReservationStatisticsWorker.new.perform(reservation.id) }]
      operations.each do |operation|
        threads << Thread.new do
          Reservation.connection_pool.with_connection do |connection|
            ready << connection.raw_connection.backend_pid
            Timeout.timeout(15) { operation.call }
          end
        end
      end
      pids = threads.map { ready.pop }
      Timeout.timeout(10) do
        Reservation.uncached do
          until pids.all? { |pid| Reservation.connection.select_value("SELECT cardinality(pg_blocking_pids(#{pid})) > 0") }
            threads.each { |thread| thread.value unless thread.alive? }
            sleep 0.01
          end
        end
      end
      assert_equal [1, 6], measures(reservation)
    end
    assert threads.first.value
    assert_equal false, threads.second.value
    threads.last.value
    ReservationStatisticsWorker.drain
    assert_not reservation.reload.statistics_pending?
    assert_equal 1, reservation.slots_reservations.where(canceled_at: nil).count
    assert_equal [1, 3], measures(reservation)
  ensure
    threads&.each { |thread| thread.join(20) }
    if reservation
      client.indices.refresh(index: 'stats')
      client.delete_by_query(index: 'stats', type: 'machine', refresh: true, body: { query: query })
      Notification.where(attached_object: reservation.slots_reservations.to_a + [reservation]).destroy_all
      reservation.destroy!
    end
    slots&.each(&:destroy!)
    ReservationStatisticsWorker.clear
  end

  test 'a nightly rebuild that read the slots before a cancellation cannot overwrite the cancellation' do
    ReservationStatisticsWorker.clear
    day = Time.zone.local(2020, 8, 1, 9)
    reservation = create_statistics_reservation(Machine.first!, day, [1, 2])
    slots = reservation.slots.to_a
    client = Elasticsearch::Model.client
    query = { term: { reservationId: reservation.id } }
    builder = Statistics::Builders::ReservationsBuilderService
    builder.build(start_date: day, end_date: day)
    assert_equal [1, 3], measures(reservation)
    paused = Queue.new
    resume = Queue.new
    documents = builder.method(:documents)
    pause_nightly = lambda do |*args|
      documents.call(*args).tap do
        next unless Thread.current[:pause_statistics] && args.first.id == reservation.id

        paused << true
        resume.pop
      end
    end
    threads = []
    builder.stub(:documents, pause_nightly) do
      threads << Thread.new do
        Thread.current[:pause_statistics] = true
        Reservation.connection_pool.with_connection { Timeout.timeout(15) { builder.build(start_date: day, end_date: day) } }
      end
      Timeout.timeout(10) { paused.pop }
      ready = Queue.new
      first_id = reservation.slots_reservations.order(:id).first.id
      threads << Thread.new do
        Reservation.connection_pool.with_connection do |connection|
          ready << connection.raw_connection.backend_pid
          Timeout.timeout(15) { SlotsReservationsService.cancel(SlotsReservation.find(first_id)) }
        end
      end
      pid = ready.pop
      Timeout.timeout(10) do
        Reservation.uncached do
          sleep 0.01 until !threads.last.alive? || Reservation.connection.select_value("SELECT cardinality(pg_blocking_pids(#{pid})) > 0")
        end
      end
      # A job dispatched before the paused rebuild writes would let the rebuild overwrite it with the pre-cancellation hours.
      ReservationStatisticsWorker.drain
      resume << true
      threads.each(&:value)
    end
    ReservationStatisticsWorker.drain
    assert_equal [1, 2], measures(reservation)
  ensure
    resume&.push(true)
    threads&.each { |thread| thread.join(20) }
    if reservation
      client.indices.refresh(index: 'stats')
      client.delete_by_query(index: 'stats', type: 'machine', refresh: true, body: { query: query })
      Notification.where(attached_object: reservation.slots_reservations.to_a + [reservation]).destroy_all
      reservation.destroy!
    end
    slots&.each(&:destroy!)
    ReservationStatisticsWorker.clear
  end

  private

  def measures(reservation)
    hits(reservation).pluck('_source').pluck('stat')
  end
end
