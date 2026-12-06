# frozen_string_literal: true

# Asynchronously generate the statistics for the last passed day.
# This worker is triggered every nights, see schedule.yml
class StatisticWorker
  include Sidekiq::Worker

  def perform
    return unless Setting.get('statistics_module')

    Reservation.where(statistics_pending: true).in_batches do |batch|
      batch.pluck(:id).each { |id| ReservationStatisticsWorker.perform_async(id) }
    end
    Statistics::BuilderService.generate_statistic
  end
end
