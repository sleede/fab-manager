# frozen_string_literal: true

# Publish the committed state, including cancellations older than the nightly reporting window.
class ReservationStatisticsWorker
  include Sidekiq::Worker

  def perform(reservation_id)
    reservation = Reservation.find_by(id: reservation_id)
    return unless reservation && Setting.get('statistics_module')

    reservation.with_lock do
      next unless reservation.statistics_pending?

      Statistics::Builders::ReservationsBuilderService.replace(reservation)
      reservation.update_column(:statistics_pending, nil) # rubocop:disable Rails/SkipsModelValidations
    end
  end
end
