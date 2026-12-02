# frozen_string_literal: true

require 'csv'
require 'tempfile'

# Only data used by the member importer crosses the upload boundary.
class Members::ImportCsv
  class Invalid < StandardError; end

  FIELDS = %w[id gender first_name last_name username email external_id birthdate address phone group tags trainings website job
              interests softwares allow_contact allow_newsletter organization_name organization_address facebook twitter viadeo linkedin
              instagram youtube vimeo dailymotion github echosciences pinterest lastfm flickr].freeze
  MATCH_FIELDS = %w[id username email].freeze

  def self.rows(io, match_field)
    limit = Rails.application.secrets.max_import_size&.to_i || 5.megabytes
    data = io.read(limit + 1).to_s.force_encoding(Encoding::UTF_8)
    raise Invalid unless data.bytesize <= limit && data.valid_encoding? && MATCH_FIELDS.include?(match_field)

    csv = CSV.new(data.delete_prefix("\uFEFF"), col_sep: ';')
    headers = csv.shift
    raise Invalid unless headers && headers.count(match_field) == 1

    names = headers & FIELDS
    raise Invalid unless names.all? { |name| headers.count(name) == 1 }

    indices = names.map { |name| headers.index(name) }
    csv.each do |fields|
      raise Invalid if fields.size > headers.size

      yield names.zip(fields.values_at(*indices)).to_h
    end
  rescue CSV::MalformedCSVError
    raise Invalid, 'Invalid member import CSV', cause: nil
  end

  def self.filter(upload, match_field)
    raise Invalid unless upload.is_a?(ActionDispatch::Http::UploadedFile) && File.extname(upload.original_filename.to_s).casecmp?('.csv')

    Tempfile.create(['members', '.csv']) do |clean|
      clean.binmode
      csv = CSV.new(clean, col_sep: ';')
      wrote_header = false
      rows(upload, match_field) do |row|
        csv << row.keys unless wrote_header
        wrote_header = true
        csv << row.values
      end
      raise Invalid unless wrote_header

      clean.rewind
      yield ActionDispatch::Http::UploadedFile.new(tempfile: clean, filename: 'members.csv', type: 'text/csv')
    end
  end
end
