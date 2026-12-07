# frozen_string_literal: true

require 'test_helper'
require 'rubyXL'

module Exports; end

class Exports::EmptyExportTest < ActionDispatch::IntegrationTest
  setup do
    login_as(users(:user1), scope: :user)
    Role.find_by!(name: 'member').users.clear
    ActiveRecord::Base.connection.execute('SET CONSTRAINTS availability_export_changed IMMEDIATE')
    # Clear the fixture sources and their foreign-key dependents inside the test transaction.
    ActiveRecord::Base.connection.execute('TRUNCATE subscriptions, reservations, availabilities CASCADE')
    @export_files = []
  end

  teardown do
    FileUtils.rm_f(@export_files)
  end

  {
    'members' => 'export_members.members',
    'subscriptions' => 'export_subscriptions.subscriptions',
    'reservations' => 'export_reservations.reservations'
  }.each do |type, worksheet|
    test "generate and reuse an empty #{type} export" do
      path = "/api/members/export_#{type}.xlsx"
      export = complete_empty_export('users', type, path, UsersExportWorker)

      assert_header_only RubyXL::Parser.parse(export.file)[I18n.t(worksheet)]
      assert_reused_export path, export
    end
  end

  test 'generate and reuse an empty calendar export, then refresh it when an availability is added' do
    path = '/api/availabilities/export_index.xlsx'
    export = complete_empty_export('availabilities', 'index', path, AvailabilitiesExportWorker)
    RubyXL::Parser.parse(export.file).worksheets.each { |sheet| assert_header_only sheet }
    assert_reused_export path, export

    machine = Machine.first
    travel 1.minute do
      start_at = 2.days.from_now.change(hour: 10)
      Availability.create!(available_type: 'machines', machine_ids: [machine.id], start_at: start_at,
                           end_at: start_at + 1.hour, slot_duration: 60)
      assert_not Reservation.exists?
      assert_export_status 'availabilities', 'index', nil
    end

    travel 2.minutes do
      updated_export = request_export(path)
      AvailabilitiesExportWorker.new.perform(updated_export.id)
      sheet = RubyXL::Parser.parse(updated_export.file)[I18n.t('export_availabilities.machines')]
      assert_equal machine.name, sheet[1][3].value
      assert_equal 0, sheet[1][4].value
      assert_export_status 'availabilities', 'index', updated_export.id
      assert_reused_export path, updated_export
    end
  end

  test 'refresh an empty member export when the first member has no subscription' do
    path = '/api/members/export_members.xlsx'
    export = complete_empty_export('users', 'members', path, UsersExportWorker)
    member = travel 1.minute do
      first_member = User.create!(username: 'first-member', email: 'member@example.test', password: 'Testpassword1$',
                                  profile_attributes: { first_name: 'First', last_name: 'Member', phone: '0123456789' },
                                  statistic_profile_attributes: { gender: true, birthday: 18.years.ago })
      assert_not Subscription.exists?
      assert_export_status 'users', 'members', nil
      first_member
    end

    travel 2.minutes do
      updated_export = request_export(path)
      assert_not_equal export.id, updated_export.id
      UsersExportWorker.new.perform(updated_export.id)
      sheet = RubyXL::Parser.parse(updated_export.file)[I18n.t('export_members.members')]
      assert_equal member.id, sheet[1][0].value
      assert_equal I18n.t('export_members.without_subscriptions'), sheet[1][16].value
      assert_export_status 'users', 'members', updated_export.id
      assert_reused_export path, updated_export
    end
  end

  test 'report an empty export as unavailable after its file is removed and regenerate it' do
    path = '/api/availabilities/export_index.xlsx'
    export = complete_empty_export('availabilities', 'index', path, AvailabilitiesExportWorker)
    File.delete(export.file)

    assert_export_status 'availabilities', 'index', nil
    assert_not_equal export.id, request_export(path).id
  end

  private

  def complete_empty_export(category, type, path, worker)
    assert_export_status(category, type, nil)
    export = request_export(path)
    assert_export_status(category, type, nil)
    assert_not File.exist?(export.file)
    worker.new.perform(export.id)
    assert_export_status(category, type, export.id)
    assert Notification.exists?(attached_object: export)
    export
  end

  def request_export(path)
    assert_difference('Export.count', 1) { get path }
    assert_response :ok
    assert_equal 'application/json', response.media_type
    Export.find(json_response(response.body).fetch(:export_id)).tap { |export| @export_files << export.file }
  end

  def assert_export_status(category, type, id)
    post '/api/exports/status', params: { category: category, type: type }, as: :json
    assert_response :ok
    assert_equal({ exists: id.present?, id: id }, json_response(response.body))
  end

  def assert_header_only(sheet)
    assert_equal 1, sheet.sheet_data.size
  end

  def assert_reused_export(path, export)
    assert_no_difference('Export.count') { get path }
    assert_response :ok
    assert_equal Mime[:xlsx].to_s, response.media_type
    assert_equal File.binread(export.file), response.body.b
  end
end
