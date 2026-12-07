# frozen_string_literal: true

# Separate uploads managed by the new retention policy from historical sources.
class TrackMemberImportCleanup < ActiveRecord::Migration[7.0]
  def change
    change_table :imports, bulk: true do |table|
      table.datetime :source_expires_at
      table.boolean :notification_pending, default: false, null: false
    end
  end
end
