# frozen_string_literal: true

# Maintenance derives all paths from the uploader and import IDs. The legacy sweep is operator-initiated.
class Members::ImportCleanup
  def self.expired
    failures = 0
    Import.where(category: 'members', source_expires_at: ..Time.current)
          .where('attachment IS NOT NULL OR results IS NULL OR notification_pending').find_each do |record|
      MembersImportWorker.new.perform(record.id)
    rescue StandardError
      failures += 1
    end
    remove_abandoned_files
    raise 'Member import cleanup needs a retry' if failures.positive?
  end

  def self.legacy(before:, apply: false)
    counts = { candidates: 0, cleaned: 0, failed: 0 }
    Import.where(category: 'members', source_expires_at: nil, created_at: ...before).find_each do |record|
      record.with_lock do
        report = record.results ? record.results_hash : [{ error: 'source_expired' }]
        next unless record[:attachment].present? || record.results != report.to_yaml

        counts[:candidates] += 1
        record.member_source_path # Check the same storage boundary during inventory and apply.
        next unless apply

        record.discard_member_source!
        record.reload.update!(results: report.to_yaml)
        counts[:cleaned] += 1
      end
    rescue StandardError
      counts[:failed] += 1
    end
    counts
  end

  def self.remove_abandoned_files
    uploader = ImportUploader.new
    base = File.expand_path(uploader.base_store_dir, uploader.root)
    return if File.symlink?(base)

    { 'managed' => /\A[1-9]\d*\z/, 'cache' => /\A[\d-]+\z/ }.each do |namespace, pattern|
      root = File.join(base, namespace)
      next unless File.directory?(root) && !File.symlink?(root)

      Dir.each_child(root) do |name|
        next unless pattern.match?(name)
        next if namespace == 'managed' && Import.exists?(id: name)

        remove_stale_upload(File.join(root, name))
      rescue Errno::ENOENT, Errno::ENOTEMPTY
        next # The uploader or a concurrent sweep completed first.
      end
    end
  end

  def self.remove_stale_upload(dir)
    return unless File.directory?(dir) && !File.symlink?(dir)

    path = File.join(dir, 'members.csv')
    File.unlink(path) if !File.symlink?(path) && File.file?(path) && File.mtime(path) <= Import::SOURCE_LIFETIME.ago
    Dir.rmdir(dir) if Dir.empty?(dir) && File.mtime(dir) <= Import::SOURCE_LIFETIME.ago
  end
  private_class_method :remove_stale_upload
end
