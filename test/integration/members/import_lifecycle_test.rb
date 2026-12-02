# frozen_string_literal: true

require 'test_helper'
require 'csv'
require 'minitest/mock'

class ImportLifecycleTest < ActionDispatch::IntegrationTest
  setup do
    @admin = users(:user1)
    @member = users(:user2)
    @secret = SecurePassword.generate
    login_as(@admin, scope: :user)
  end

  test 'the stored source contains no historical password' do
    record = upload_legacy
    assert_not File.binread(record.attachment.path).include?(@secret), 'credential retained in import storage'
  end

  test 'completion removes the source and leaves the report accessible' do
    record = upload_legacy
    path = record.attachment.path
    assert File.file?(path)
    MembersImportWorker.new.perform(record.id)
    assert_not File.exist?(path), 'completed import still has a source file'
    get "/api/imports/#{record.id}", headers: default_headers
    assert_response :success
    assert_not response.body.include?(@secret)
  end

  test 'legacy update leaves the existing password unchanged' do
    digest = @member.encrypted_password
    MembersImportWorker.new.perform(upload_legacy.id)
    assert @member.reload.encrypted_password == digest, 'import replaced an existing credential'
    assert_equal 'Synthetic', @member.profile.first_name
  end

  test 'invalid uploads create neither a stored import nor a job' do
    assert_no_difference(['Import.count', 'MembersImportWorker.jobs.size']) do
      upload_csv("id;password\n1;invalid\"quote#{@secret}")
      assert_response :unprocessable_entity
      assert_not response.body.include?(@secret)
      upload_csv("id;email\n2;\xFF".b)
      assert_response :unprocessable_entity
    end
  end

  test 'a missing stored file produces a terminal report' do
    record = upload_legacy
    File.unlink(record.attachment.path)
    MembersImportWorker.new.perform(record.id)
    assert_equal [{ error: 'invalid_source' }], record.reload.results_hash
    assert_nil record[:attachment]
  end

  test 'unexpected failures roll back row changes and retries reuse only the filtered file' do
    record = upload_legacy
    path = record.attachment.path
    original = @member.profile.first_name
    worker = MembersImportWorker.new
    failure = lambda do |_record|
      @member.profile.update!(first_name: 'Uncommitted')
      raise @secret
    end
    Members::ImportService.stub(:import, failure) do
      error = assert_raises(RuntimeError) { worker.perform(record.id) }
      assert_equal 'Member import could not finish (RuntimeError)', error.message
      assert_nil error.cause
    end
    assert_equal original, @member.profile.reload.first_name
    assert_nil record.reload.results
    assert File.file?(path)
    assert_not File.binread(path).include?(@secret)
    worker.perform(record.id)
    assert_equal 'Synthetic', @member.profile.reload.first_name
    assert_not File.exist?(path)
  end

  test 'retry exhaustion finalizes an interrupted import without replaying rows' do
    record = upload_legacy
    path = record.attachment.path
    MembersImportWorker.sidekiq_retries_exhausted_block.call({ 'args' => [record.id] }, IOError.new)
    assert_equal [{ error: 'processing_failed' }], record.reload.results_hash
    assert_not File.exist?(path)
    MembersImportWorker.new.perform(record.id)
    assert_not_equal 'Synthetic', @member.profile.reload.first_name
  end

  test 'notification failure leaves only a report and never replays member changes' do
    record = upload_legacy
    path = record.attachment.path
    worker = MembersImportWorker.new
    NotificationsMailer.stub(:send_mail_by, ->(*) { raise @secret }) do
      assert_raises(RuntimeError) { worker.perform(record.id) }
    end
    assert_not File.exist?(path)
    assert record.reload.notification_pending?
    assert_not record.results.include?(@secret)
    @member.profile.update!(first_name: 'After import')
    notification = Notification.find_by!(attached_object: record)
    assert_no_difference(-> { Notification.where(attached_object: record).count }) do
      assert_enqueued_jobs 1, only: ActionMailer::MailDeliveryJob do
        2.times { worker.perform(record.id) }
      end
    end
    assert_equal notification.id, Notification.find_by!(attached_object: record).id
    assert_equal 'After import', @member.profile.reload.first_name
    assert_not record.reload.notification_pending?
    get "/api/imports/#{record.id}", headers: default_headers
    assert_response :success
    assert_not response.body.include?(@secret)
    assert_equal [record.id], MembersImportWorker.jobs.last.fetch('args')
  end

  test 'hourly cleanup expires abandoned uploads and preserves a fresh source' do
    stale = upload_legacy
    path = stale.attachment.path
    travel Import::SOURCE_LIFETIME + 1.minute do
      fresh = upload_legacy
      MemberImportCleanupWorker.new.perform
      assert File.file?(fresh.attachment.path)
      assert_not File.exist?(path)
      assert_equal [{ error: 'source_expired' }], stale.reload.results_hash
    end
  end

  test 'private orphan sweep only unlinks old managed files and skips symlinks' do
    record = upload_legacy
    root = File.dirname(record.attachment.path, 2)
    Dir.mktmpdir do |outside|
      sentinel = File.join(outside, 'members.csv')
      File.write(sentinel, @secret)
      orphan = File.join(root, (Import.maximum(:id) + 10).to_s)
      link = File.join(root, (Import.maximum(:id) + 11).to_s)
      Dir.mkdir(orphan)
      file = File.join(orphan, 'members.csv')
      File.write(file, 'sanitized')
      File.symlink(outside, link)
      begin
        travel Import::SOURCE_LIFETIME + 1.minute do
          Members::ImportCleanup.remove_abandoned_files
          assert_not File.exist?(file)
          assert File.file?(sentinel)
          assert File.file?(record.attachment.path)
        end
      ensure
        File.unlink(link)
      end
    end
  end

  test 'a privileged CSV creation queues an invitation and filters credentials from storage, jobs, logs and report' do
    email = 'fm17-invited@example.test'
    csv = CSV.generate(col_sep: ';') do |out|
      out << %w[id username email first_name last_name group password password_confirmation]
      out << [nil, 'fm17-invited', email, 'Test', 'Import', Group.first.slug, @secret, @secret]
    end
    stream = StringIO.new
    logger = ActiveSupport::Logger.new(stream)
    original = [Rails.logger, ActiveRecord::Base.logger, ActionController::Base.logger, ActiveJob::Base.logger]
    Rails.logger = ActiveRecord::Base.logger = ActionController::Base.logger = ActiveJob::Base.logger = logger
    upload_csv(csv)
    assert_response :created
    record = Import.find(json_response(response.body)[:id])
    assert_not File.binread(record.attachment.path).include?(@secret)
    assert_equal [record.id], MembersImportWorker.jobs.last.fetch('args')
    MembersImportWorker.new.perform(record.id)
    user = User.find_by!(email: email)
    assert user.password_invitation_pending?
    assert_not user.valid_password?(@secret)
    job = enqueued_jobs.find { |item| item[:args].include?('notify_user_account_created') }
    assert job
    assert job[:args].last.fetch('args') == [{ '_aj_globalid' => user.to_global_id.to_s }]
    assert_not Sidekiq.dump_json(enqueued_jobs.pluck(:args)).include?(@secret)
    assert_not record.reload.results.include?(@secret)
    assert_not stream.string.include?(@secret), 'import logged a credential'
  ensure
    Rails.logger, ActiveRecord::Base.logger, ActionController::Base.logger, ActiveJob::Base.logger = original if original
  end

  test 'a cleanup failure retries deletion after the business transaction has committed' do
    record = upload_legacy
    path = record.attachment.path
    unlink = File.method(:unlink)
    blocked = lambda do |*paths|
      raise IOError if paths.include?(path)

      unlink.call(*paths)
    end
    File.stub(:unlink, blocked) do
      assert_raises(RuntimeError) { MembersImportWorker.new.perform(record.id) }
    end
    assert File.file?(path)
    assert record.reload.results.present?
    @member.profile.update!(first_name: 'Kept')
    MembersImportWorker.new.perform(record.id)
    assert_not File.exist?(path)
    assert_equal 'Kept', @member.profile.reload.first_name
  end

  private

  def upload_legacy
    upload_csv(CSV.generate(col_sep: ';') do |csv|
      csv << %w[id first_name password]
      csv << [@member.id, 'Synthetic', @secret]
    end)
    assert_response :created
    Import.find(json_response(response.body)[:id])
  end

  def upload_csv(content)
    Tempfile.create(['members', '.csv']) do |file|
      file.binmode
      file.write(content)
      file.rewind
      upload = Rack::Test::UploadedFile.new(file.path, 'text/csv')
      post '/api/imports/members', params: { import_members: upload, update_field: 'id' }, headers: default_headers
    end
  end
end
