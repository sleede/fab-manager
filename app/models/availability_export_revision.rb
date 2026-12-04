# frozen_string_literal: true

# Shared revision of the database inputs read by the availability workbook.
class AvailabilityExportRevision < ApplicationRecord
  SINGLETON_ID = 1

  def self.current
    uncached { where(id: SINGLETON_ID).pick(:revision) } || 0
  end

  def self.with_current_lock
    record = find_by(id: SINGLETON_ID) || create_or_find_by!(id: SINGLETON_ID)
    record.with_lock { yield record.revision }
  end
end
