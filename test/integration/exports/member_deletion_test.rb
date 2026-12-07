# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'
require 'rubyXL'

module Exports; end

class Exports::MemberDeletionTest < ActionDispatch::IntegrationTest
  # The worker and the deleting transaction must see real commits on separate connections.
  self.use_transactional_tests = false

  TYPES = %w[members reservations subscriptions].freeze
  STATISTICS_QUERY = '{"query":{"bool":{"must":[{"term":{"type":"booking"}},{"range":{"date":{"gte":"2015-06-01T02:00:00+02:00",' \
                     '"lte":"2015-06-30T23:59:59+02:00"}}}]}},"sort":[{"date":{"order":"desc"}}],"aggs":{"total_ca":{"sum":' \
                     '{"field":"ca"}},"average_age":{"avg":{"field":"age"}},"total_stat":{"sum":{"field":"stat"}}}}'

  setup do
    @admin = users(:user1)
    @member = reservations('reservation_1').user
    @email = @member.email
    @names = [@member.profile.first_name, @member.profile.last_name, @member.profile.full_name]
    @files = []
    login_as(@admin, scope: :user)
  end

  teardown do
    Warden.test_reset!
    FileUtils.rm_f(@files)
  end

  test 'deletion revokes all personal workbooks and links and preserves anonymized history and financial documents' do
    assert_equal @member, subscriptions('subscription_3').user
    invoice = invoices('invoice_3')
    assert_equal @member, invoice.user
    archive = accounting_periods(:period2015)
    documents = [invoice.file, archive.archive_file].index_with { |path| Digest::SHA256.file(path).hexdigest }

    history = {}
    originals = TYPES.map do |type|
      export = request_workbook(type)
      rows = download_rows(export)
      member_row = rows.find { |row| row.first == @member.id }
      assert_not_nil member_row
      assert_equal @email, member_row[type == 'members' ? 4 : 2]
      if type == 'members'
        assert_equal @names[0..1].reverse, member_row[2..3]
      else
        assert_equal @names.last, member_row[1]
        history[type] = member_row.drop(3)
      end
      export
    end
    # Historical variants can belong to another requester and carry any key, query or extension.
    other_admin = users(:user2)
    other_admin.add_role(:admin)
    variants = TYPES.map do |type|
      export = Export.create!(category: 'users', export_type: type, user: other_admin,
                              key: 'legacy', query: '{}', extension: 'csv')
      @files << export.file
      File.write(export.file, @email)
      export
    end
    # Statistics workbooks list the user name, email and phone of each entry.
    variants << Export.create!(category: 'statistics', export_type: 'global', user: other_admin, query: '{}').tap do |export|
      @files << export.file
      File.write(export.file, @email)
    end

    delete "/api/members/#{@member.id}", as: :json
    assert_response :no_content
    assert_not User.exists?(@member.id)
    (originals + variants).each do |export|
      assert_not File.exist?(export.file), export.filename
      # Test mode propagates the RecordNotFound mapped to HTTP 404 in production.
      assert_raises(ActiveRecord::RecordNotFound) { get "/api/exports/#{export.id}/download.#{export.extension}" }
    end

    TYPES.each do |type|
      post '/api/exports/status', params: { category: 'users', type: type }, as: :json
      assert_response :ok
      assert_equal({ exists: false, id: nil }, json_response(response.body))
      rows = download_rows(request_workbook(type))
      (@names + [@email]).each { |identity| assert_not_includes rows.flatten, identity }
      if type == 'members'
        assert_not_includes rows.map(&:first), @member.id
      else
        assert_includes rows, [nil, I18n.t("export_#{type}.deleted_user"), nil, *history.fetch(type)]
      end
    end
    assert_nil reservations('reservation_1').reload.user
    assert_nil subscriptions('subscription_3').reload.user
    assert invoice.reload.persisted?
    assert archive.reload.persisted?
    documents.each { |path, digest| assert_equal digest, Digest::SHA256.file(path).hexdigest }
  end

  test 'rolling back deletion restores every link with its original bytes' do
    originals = TYPES.map { |type| request_workbook(type) }.index_with { |export| File.binread(export.file) }
    User.transaction do
      @member.destroy!
      raise ActiveRecord::Rollback
    end

    assert User.exists?(@member.id)
    originals.each do |export, bytes|
      get "/api/exports/#{export.id}/download.xlsx"
      assert_response :ok
      assert_equal bytes, response.body.b
    end
  end

  test 'a worker holding pre-deletion workbook bytes cannot publish or notify after deletion' do
    export = Export.create!(category: 'users', export_type: 'reservations', user: @admin)
    @files << export.file
    render = ApplicationController.method(:render)
    delete_after_render = lambda do |**options|
      render.call(**options).tap do
        Thread.new { User.connection_pool.with_connection { User.find(@member.id).destroy! } }.value
      end
    end
    ApplicationController.stub(:render, delete_after_render) { UsersExportWorker.new.perform(export.id) }
    UsersExportWorker.new.perform(export.id) # queued retry of the same delivery

    assert_not File.exist?(export.file)
    assert_not Notification.exists?(attached_object: export)
  end

  test 'deletion revokes a cached statistics workbook and its regeneration no longer identifies the member' do
    reservation = Reservation.find(2)
    member = reservation.user
    identity = [member.profile.full_name, member.email]
    Stats::Machine.refresh_index!
    ::Statistics::BuilderService.generate_statistic({ start_date: '2015-06-01'.to_date.beginning_of_day,
                                                      end_date: '2015-06-30'.to_date.end_of_day })
    Stats::Machine.refresh_index!
    original = request_statistics
    assert_equal identity, statistics_rows(original).first[1..2]

    delete "/api/members/#{member.id}", as: :json
    assert_response :no_content
    assert_not File.exist?(original.file)
    assert_raises(ActiveRecord::RecordNotFound) { get "/api/exports/#{original.id}/download.xlsx" }
    assert_nil ExportService.last_export('statistics/machine', STATISTICS_QUERY, 'booking')

    regenerated = request_statistics
    assert_not_equal original.id, regenerated.id
    row = statistics_rows(regenerated).first
    assert_equal [I18n.t('export.deleted_user'), ''], row[1..2]
    assert_equal reservation.created_at.to_date, row[0].to_date
  end

  test 'a statistics worker cannot publish a workbook rendered before the deletion committed' do
    export = Export.create!(category: 'statistics', export_type: 'global', user: @admin, query: '{}')
    @files << export.file
    member_id = @member.id
    email = @email
    service = Object.new
    service.define_singleton_method(:export_global) do |request|
      File.write(request.file, email)
      Thread.new { User.connection_pool.with_connection { User.find(member_id).destroy! } }.value
    end
    StatisticsExportService.stub(:new, service) { StatisticsExportWorker.new.perform(export.id) }
    StatisticsExportWorker.new.perform(export.id) # queued retry of the same delivery

    assert_not File.exist?(export.file)
    assert_not Notification.exists?(attached_object: export)
  end

  test 'a request racing the deletion commit cannot retain pre-deletion data' do
    started = Queue.new
    request = nil
    User.transaction do
      @member.destroy!
      request = Thread.new do
        Export.connection_pool.with_connection do |connection|
          started << connection.raw_connection.backend_pid
          export = Export.create!(category: 'users', export_type: 'subscriptions', user_id: @admin.id)
          UsersExportWorker.new.perform(export.id)
          export
        end
      end
      pid = started.pop
      # Commit once the request has either finished or reached a database lock held by this transaction.
      Timeout.timeout(10) do
        sleep 0.01 while request.alive? && !blocked_by_deletion?(pid)
      end
    end

    export = request.value
    @files << export.file
    assert_not_includes download_rows(export).flatten, @email
  ensure
    request&.join(10)
  end

  private

  def blocked_by_deletion?(pid)
    Export.uncached { Export.connection.select_value("SELECT pg_backend_pid() = ANY(pg_blocking_pids(#{pid}))") }
  end

  def request_workbook(type)
    get "/api/members/export_#{type}.xlsx"
    assert_response :ok
    assert_equal Mime[:json].to_s, response.media_type
    export = Export.find(json_response(response.body).fetch(:export_id))
    @files << export.file
    UsersExportWorker.new.perform(export.id)
    export
  end

  def request_statistics
    post '/stats/machine/export', params: { type_key: 'booking', body: STATISTICS_QUERY }
    assert_response :ok
    assert_equal Mime[:json].to_s, response.media_type
    export = Export.find(json_response(response.body).fetch(:export_id))
    @files << export.file
    StatisticsExportWorker.new.perform(export.id)
    assert Notification.exists?(attached_object: export)
    export
  end

  def statistics_rows(export)
    get "/api/exports/#{export.id}/download.xlsx"
    assert_response :ok
    sheet = RubyXL::Parser.parse_buffer(response.body)[StatisticIndex.find_by!(es_type_key: 'machine').label]
    sheet.sheet_data.rows.drop(5).map { |row| row.cells.map { |cell| cell&.value } }
  end

  def download_rows(export)
    get "/api/exports/#{export.id}/download.xlsx"
    assert_response :ok
    assert_equal Mime[:xlsx].to_s, response.media_type
    RubyXL::Parser.parse_buffer(response.body).worksheets.first.sheet_data.rows.drop(1).map do |row|
      row.cells.map { |cell| cell&.value }
    end
  end
end
