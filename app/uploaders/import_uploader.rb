# frozen_string_literal: true

# CarrierWave uploader for import files.
# This file defines the parameters for these uploads
class ImportUploader < CarrierWave::Uploader::Base
  include UploadHelper

  # Choose what kind of storage to use for this uploader:
  storage :file
  after :remove, :delete_empty_dirs

  # Override the directory where uploaded files will be stored.
  # This is a sensible default for uploaders that are meant to be mounted:

  def store_dir
    model.source_expires_at ? "#{base_store_dir}/managed/#{model.id}" : "#{base_store_dir}/#{model.id}"
  end

  def base_store_dir
    '../imports'
  end

  def cache_dir
    "#{base_store_dir}/cache"
  end

  def checked_path(identifier)
    raise 'Invalid member import path' unless model.category == 'members' && model.id.to_s.match?(/\A[1-9]\d*\z/)
    raise 'Invalid member import filename' unless identifier.match?(%r{\A[^\\/\x00]+\.csv\z}i)

    base = File.expand_path(base_store_dir, root)
    directory = File.expand_path(store_dir, root)
    path = File.join(directory, identifier)
    ancestors = [base, directory, path]
    ancestors << File.join(base, 'managed') if model.source_expires_at
    raise 'Unsafe member import path' if ancestors.any? { |part| File.symlink?(part) }
    raise 'Invalid member import source' if File.exist?(path) && !File.file?(path)

    path
  end

  # Add a white list of extensions which are allowed to be uploaded.
  # For images you might use something like this:
  def extension_allowlist
    %w[csv]
  end

  def content_type_allowlist
    %w[text/csv]
  end
end
