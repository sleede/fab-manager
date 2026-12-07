# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'
require 'rubyXL'

module Exports; end

class Exports::AvailabilityFreshnessTest < ActionDispatch::IntegrationTest
  EXPORT_PATH = '/api/availabilities/export_index.xlsx'

  setup do
    login_as(users(:user1), scope: :user)
    ActiveRecord::Base.connection.execute('SET CONSTRAINTS availability_export_changed IMMEDIATE')
    ActiveRecord::Base.connection.execute('TRUNCATE reservations, availabilities CASCADE')
    @files = []
    @machine = Machine.first
    start_at = 2.days.from_now.change(hour: 10)
    @availability = Availability.create!(available_type: 'machines', machine_ids: [@machine.id], start_at: start_at,
                                         end_at: start_at + 2.hours, slot_duration: 60)
    @first_slot = Slot.create!(availability: @availability, start_at: start_at, end_at: start_at + 1.hour)
    @second_slot = Slot.create!(availability: @availability, start_at: start_at + 1.hour, end_at: start_at + 2.hours)
  end

  teardown do
    FileUtils.rm_f(@files)
  end

  test 'requests and tracking refresh the workbook when a booking is added, moved or canceled' do
    original = generate_export([0, 0])
    availability_updated_at = @availability.reload.updated_at

    booking = travel(1.minute) do
      reservation = Reservation.create!(reservable: @machine, statistic_profile: statistic_profiles(:jdupont))
      SlotsReservation.create!(reservation: reservation, slot: @first_slot)
    end
    assert_equal availability_updated_at, @availability.reload.updated_at

    travel 2.minutes do
      assert_status nil
      generate_export([1, 0])
      assert_snapshot_download original
    end
    reservation_updated_at = booking.reservation.updated_at

    travel 3.minutes do
      put "/api/slots_reservations/#{booking.id}", params: { slots_reservation: { slot_id: @second_slot.id } }, as: :json
      assert_response :ok
      assert_equal reservation_updated_at, booking.reservation.reload.updated_at
      generate_export([0, 1])
    end

    travel 4.minutes do
      put "/api/slots_reservations/#{booking.id}/cancel", as: :json
      assert_response :ok
      assert booking.reload.canceled_at
      assert_equal availability_updated_at, @availability.reload.updated_at
      generate_export([0, 0])
    end
  end

  test 'deleting the last availability replaces its workbook with a reusable empty one' do
    original = generate_export([0, 0])
    @availability.reload.destroy!
    assert_status nil
    assert_snapshot_download original

    empty_export = generate_export([])
    assert_reused empty_export
  end

  test 'one pending request is reused until its workbook is ready; a missing file is regenerated' do
    pending = request_export
    assert_status nil
    assert_no_difference('Export.count') { get EXPORT_PATH }
    assert_response :ok
    assert_equal pending.id, json_response(response.body).fetch(:export_id)

    worker = AvailabilitiesExportWorker.new
    worker.perform(pending.id)
    assert_no_difference('Notification.where(attached_object: pending).count') { worker.perform(pending.id) }
    assert_reused pending
    File.delete(pending.file)
    assert_status nil
    replacement = generate_export([0, 0])
    assert_not_equal pending.id, replacement.id
  end

  test 'a reused pending request is queued again and its duplicate deliveries notify once' do
    AvailabilitiesExportWorker.jobs.clear
    pending = request_export
    assert_difference('AvailabilitiesExportWorker.jobs.size', 1) { get EXPORT_PATH }
    assert_equal pending.id, json_response(response.body).fetch(:export_id)
    assert_equal([[pending.id], [pending.id]], AvailabilitiesExportWorker.jobs.map { |job| job['args'] })

    assert_difference('Notification.where(attached_object: pending).count', 1) do
      AvailabilitiesExportWorker.drain
    end
    assert_reused pending
    assert_no_difference('AvailabilitiesExportWorker.jobs.size') { get EXPORT_PATH }
  end

  test 'a change committed while the workbook renders delivers the snapshot without offering it as current' do
    pending = request_export
    service = AvailabilitiesExportService.new
    render = service.method(:export_index)
    rename = lambda do
      render.call.tap { @machine.update!(name: 'Renamed during export') }
    end
    AvailabilitiesExportService.stub(:new, service) do
      service.stub(:export_index, rename) do
        assert_difference('Notification.where(attached_object: pending).count', 1) do
          AvailabilitiesExportWorker.new.perform(pending.id)
        end
      end
    end

    assert pending.reload.availability_generated_at?
    assert_status nil
    assert_snapshot_download pending
    replacement = generate_export([0, 0])
    sheet = RubyXL::Parser.parse(replacement.file)[I18n.t('export_availabilities.machines')]
    assert_equal 'Renamed during export', sheet[1][3].value
  end

  test 'irrelevant reservation edits do not invalidate the workbook' do
    reservation = Reservation.create!(reservable: @machine, statistic_profile: statistic_profiles(:jdupont))
    SlotsReservation.create!(reservation: reservation, slot: @first_slot)
    export = travel(1.minute) { generate_export([1, 0]) }
    travel(2.minutes) { reservation.update!(message: 'Changed booking notes') }

    assert_reused export
  end

  test 'tracking preserves variant filters and administrators alone can request or download a workbook' do
    export = Export.create!(category: 'availabilities', export_type: 'index', user: users(:user1), query: 'calendar', key: 'variant')
    @files << export.file
    AvailabilitiesExportWorker.new.perform(export.id)

    filters = { category: 'availabilities', type: 'index', query: 'calendar', key: 'variant', extension: 'xlsx' }
    post '/api/exports/status', params: filters, as: :json
    assert_response :ok
    assert_equal({ exists: true, id: export.id }, json_response(response.body))
    post '/api/exports/status', params: filters.merge(key: 'different'), as: :json
    assert_response :ok
    assert_equal({ exists: false, id: nil }, json_response(response.body))

    login_as(users(:user2), scope: :user)
    get EXPORT_PATH
    assert_response :forbidden
    get "/api/exports/#{export.id}/download.xlsx"
    assert_response :forbidden
  end

  test 'changing an exported setting replaces the workbook' do
    Setting.set('spaces_module', false)
    original = generate_export([0, 0])
    assert_nil RubyXL::Parser.parse(original.file)[I18n.t('export_availabilities.spaces')]

    travel(1.minute) { Setting.set('spaces_module', true) }
    replacement = generate_export([0, 0])
    assert RubyXL::Parser.parse(replacement.file)[I18n.t('export_availabilities.spaces')]
  end

  test 'a Redis outage leaves no pending request that can block a retry' do
    unavailable = ->(*) { raise Redis::CannotConnectError, 'test queue unavailable' }
    AvailabilitiesExportWorker.stub(:perform_async, unavailable) do
      assert_no_difference('Export.count') do
        assert_raises(Redis::CannotConnectError) { ExportService.request_availabilities(users(:user1)) }
      end
    end

    generate_export([0, 0])
  end

  test 'exhausted retries release the pending request and preserve a workbook another delivery published' do
    pending = request_export
    exhausted = AvailabilitiesExportWorker.sidekiq_retries_exhausted_block
    exhausted.call({ 'args' => [pending.id] }, IOError.new)
    assert_not Export.exists?(pending.id)

    ready = generate_export([0, 0])
    exhausted.call({ 'args' => [ready.id] }, IOError.new)
    assert_reused ready
  end

  private

  def request_export
    assert_difference('Export.count', 1) { get EXPORT_PATH }
    assert_response :ok
    assert_equal 'application/json', response.media_type
    Export.find(json_response(response.body).fetch(:export_id)).tap { |export| @files << export.file }
  end

  def generate_export(counts)
    assert_status nil
    export = request_export
    AvailabilitiesExportWorker.new.perform(export.id)
    assert_reused export

    sheet = RubyXL::Parser.parse_buffer(response.body.b)[I18n.t('export_availabilities.machines')]
    reservations = sheet.sheet_data.rows.drop(1).map { |row| row[4].value }
    assert_equal counts, reservations
    export
  end

  def assert_reused(export)
    assert_status export.id
    assert_no_difference('Export.count') { get EXPORT_PATH }
    assert_response :ok
    assert_equal Mime[:xlsx].to_s, response.media_type
    assert_equal File.binread(export.file), response.body.b
  end

  def assert_status(id)
    post '/api/exports/status', params: { category: 'availabilities', type: 'index' }, as: :json
    assert_response :ok
    assert_equal({ exists: id.present?, id: id }, json_response(response.body))
  end

  # The notification link keeps delivering the snapshot it announced; only the calendar request moves on.
  def assert_snapshot_download(export)
    get "/api/exports/#{export.id}/download.xlsx"
    assert_response :ok
    assert_equal File.binread(export.file), response.body.b
  end
end
