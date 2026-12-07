# frozen_string_literal: true

require 'file_size_validator'

# An Import is a file uploaded by an user that provides some data to the database.
# Currently, this is used to import some users from a CSV file
class Import < ApplicationRecord
  SOURCE_LIFETIME = 24.hours

  mount_uploader :attachment, ImportUploader
  alias cache_filtered_csv attachment=
  private :cache_filtered_csv

  belongs_to :user

  validates :attachment, file_size: { maximum: Rails.application.secrets.max_import_size&.to_i || 5.megabytes.to_i }

  before_validation :filter_member_upload
  validate { errors.add(:attachment, :invalid) if @invalid_csv }
  validates :attachment, presence: true, on: :create

  before_create { self.source_expires_at = SOURCE_LIFETIME.from_now if category == 'members' }
  after_commit :proceed_import, on: [:create]

  # Defer CarrierWave caching until the matching field is known and the upload is filtered.
  def attachment=(upload)
    @invalid_csv = false
    @incoming_csv = upload
    super if upload.nil?
  end

  def results_hash
    return unless results
    return Members::ImportReport.legacy(results) if category == 'members' && !source_expires_at

    YAML.safe_load(results, permitted_classes: [Symbol])
  end

  def member_source_path
    return if self[:attachment].blank?

    ImportUploader.new(self, :attachment).checked_path(self[:attachment])
  end

  def discard_member_source!
    return unless (path = member_source_path)

    begin
      File.unlink(path)
    rescue Errno::ENOENT
      # A previous cleanup may have removed the file before the database transaction committed.
    end
    # The file is already gone. Bypass CarrierWave callbacks so a retry only clears the pointer.
    update_column(:attachment, nil) # rubocop:disable Rails/SkipsModelValidations
    Dir.rmdir(File.dirname(path)) if Dir.exist?(File.dirname(path)) && Dir.empty?(File.dirname(path))
  end

  private

  def filter_member_upload
    return unless @incoming_csv

    Members::ImportCsv.filter(@incoming_csv, update_field) { |file| cache_filtered_csv(file) }
  rescue Members::ImportCsv::Invalid
    @invalid_csv = true
  ensure
    # Rack owns this multipart tempfile; release the original once filtering finishes.
    @incoming_csv.close(true) if @incoming_csv.is_a?(ActionDispatch::Http::UploadedFile) && @incoming_csv.tempfile.is_a?(Tempfile)
    @incoming_csv = nil
  end

  def proceed_import
    case category
    when 'members'
      MembersImportWorker.perform_async(id)
    else
      raise NoMethodError, "Unknown import service for #{category}"
    end
  end
end
