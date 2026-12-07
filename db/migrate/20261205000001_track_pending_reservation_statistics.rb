# frozen_string_literal: true

# Keep cancellation and the obligation to publish its statistics in one SQL transaction.
class TrackPendingReservationStatistics < ActiveRecord::Migration[7.0]
  def change
    add_column :reservations, :statistics_pending, :boolean
    add_index :reservations, :id, where: 'statistics_pending', name: 'index_pending_reservation_statistics'
  end
end
