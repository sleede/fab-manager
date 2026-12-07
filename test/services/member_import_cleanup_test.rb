# frozen_string_literal: true

require 'test_helper'

class MemberImportCleanupTest < ActiveSupport::TestCase
  setup do
    travel_to Time.utc(2010, 1, 10) # Keep the legacy inventory separate from later repository fixtures.
    @source_paths = []
    @secret = "Legacy;#{SecureRandom.hex(12)}\"Test!"
    @admin = users(:user1)
  end

  teardown do
    @source_paths.each { |path| File.unlink(path) if File.file?(path) }
  end

  test 'legacy inventory and apply preserve reports, fresh files and other categories' do
    old = historical_import(8.days.ago)
    fresh = historical_import(1.day.ago)
    other = historical_import(8.days.ago, category: 'other')
    old_path = old.member_source_path
    fresh_path = fresh.member_source_path
    assert_not old.results_hash.to_yaml.include?(@secret)
    assert old.results.include?(@secret)
    assert File.file?(old_path)
    assert_equal({ candidates: 1, cleaned: 0, failed: 0 }, Members::ImportCleanup.legacy(before: 7.days.ago))
    assert File.file?(old_path)
    assert old.reload.results.include?(@secret)

    assert_equal({ candidates: 1, cleaned: 1, failed: 0 }, Members::ImportCleanup.legacy(before: 7.days.ago, apply: true))
    assert_not File.exist?(old_path)
    assert_nil old.reload[:attachment]
    assert_not old.results.include?(@secret)
    assert_equal [{ row: { number: 2 } }, { status: 'update', result: true, user: @admin.id }], old.results_hash
    assert File.file?(fresh_path)
    assert other.reload[:attachment].present?
    assert_equal 0, Members::ImportCleanup.legacy(before: 7.days.ago, apply: true)[:candidates]
  end

  test 'legacy cleanup refuses a symlink and preserves its target' do
    record = historical_import(8.days.ago)
    path = record.member_source_path
    Tempfile.create('outside-import-storage') do |outside|
      File.unlink(path)
      File.symlink(outside.path, path)
      assert_equal 1, Members::ImportCleanup.legacy(before: 7.days.ago)[:failed]
      counts = Members::ImportCleanup.legacy(before: 7.days.ago, apply: true)
      assert_equal 1, counts[:failed]
      assert File.file?(outside.path)
      assert File.symlink?(path)
    ensure
      File.unlink(path) if File.symlink?(path)
    end
  end

  test 'a pending historical job ignores the original credential and rolls back malformed files' do
    record = historical_import(8.days.ago)
    path = record.member_source_path
    record.update!(results: nil)
    first_name = @admin.profile.first_name
    fields = %w[id first_name password]
    partial = csv_with_secret(fields, [@admin.id, 'Unexpected', @secret])
    File.write(path, "#{partial}\"unterminated")
    MembersImportWorker.new.perform(record.id)
    assert_equal first_name, @admin.profile.reload.first_name
    assert_equal [{ error: 'invalid_source' }], record.reload.results_hash
    assert_nil record[:attachment]
    assert_not File.exist?(path)

    valid = historical_import(8.days.ago)
    valid.update!(results: nil)
    File.write(valid.member_source_path, csv_with_secret(fields, [@admin.id, 'Historical', @secret]))
    digest = @admin.encrypted_password
    MembersImportWorker.new.perform(valid.id)
    assert_equal 'Historical', @admin.profile.reload.first_name
    assert @admin.reload.encrypted_password == digest
    assert_not valid.reload.results.include?(@secret)
  end

  test 'rake defaults to inventory and an explicit apply can be repeated' do
    record = historical_import(8.days.ago)
    path = record.member_source_path
    task_name = 'fablab:imports:cleanup_members'
    Rails.application.load_tasks unless Rake::Task.task_defined?(task_name)
    apply = ENV.delete('APPLY')
    days = ENV.delete('DAYS')
    task = Rake::Task[task_name]
    assert_equal "candidates=1 cleaned=0 failed=0\n", capture_io { task.execute }.first
    assert File.file?(path)
    ENV['APPLY'] = '1'
    assert_equal "candidates=1 cleaned=1 failed=0\n", capture_io { task.execute }.first
    assert_not File.exist?(path)
    assert_equal "candidates=0 cleaned=0 failed=0\n", capture_io { task.execute }.first
  ensure
    ENV['APPLY'] = apply
    ENV['DAYS'] = days
  end

  test 'an abandoned CarrierWave cache expires before a model is saved' do
    Tempfile.create(['members', '.csv']) do |input|
      input.write(csv_with_secret(%w[id password], [@admin.id, @secret]))
      input.rewind
      upload = ActionDispatch::Http::UploadedFile.new(tempfile: input, filename: 'old.csv', type: 'text/csv')
      record = Import.new(attachment: upload, category: 'members', update_field: 'id', user: @admin)
      assert record.valid?, record.errors.attribute_names.inspect
      path = record.attachment.path
      assert File.file?(path)
      assert_not File.binread(path).include?(@secret)
      Members::ImportCleanup.remove_abandoned_files
      assert File.file?(path)
      travel_to File.mtime(path) + Import::SOURCE_LIFETIME + 1.minute do
        Members::ImportCleanup.remove_abandoned_files
        assert_not File.exist?(path)
      end
    end
  end

  private

  def csv_with_secret(headers, values)
    CSV.generate(col_sep: ';') do |csv|
      csv << headers
      csv << values
    end
  end

  def historical_import(time, category: 'members')
    report = [{ row: { 'password' => @secret } }, { status: 'update', result: true, user: @admin.id }]
    fields = { user_id: @admin.id, created_at: time, updated_at: time, category: category, update_field: 'id',
               attachment: 'legacy.csv', results: report.to_yaml }
    # Seed the pre-migration representation without invoking the current upload filter or logging the canary.
    id = ActiveRecord::Base.logger.silence { Import.insert_all!([fields], returning: [:id]).rows.first.first } # rubocop:disable Rails/SkipsModelValidations
    record = Import.find(id)
    if category == 'members'
      path = record.member_source_path
      @source_paths << path
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, csv_with_secret(%w[id password], [@admin.id, @secret]))
    end
    record
  end
end
