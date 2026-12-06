# frozen_string_literal: true

# helpers for managing slots reservations (reservations for a time unit)
class SlotsReservationsService
  class << self
    def cancel(slot_reservation)
      slot_reservation.with_lock do
        next false if slot_reservation.canceled_at.present?

        slot_reservation.update!(canceled_at: Time.current)
      end
    end

    def validate(slot_reservation)
      if slot_reservation.update(is_valid: true)
        reservable = slot_reservation.reservation.reservable
        if reservable.is_a?(Event)
          reservable.update_nb_free_places
          reservable.save
        end
        Slots::PlacesCacheService.refresh(slot_reservation.slot)
        NotificationCenter.call type: 'notify_member_reservation_validated',
                                receiver: slot_reservation.reservation.user,
                                attached_object: slot_reservation.reservation
        NotificationCenter.call type: 'notify_admin_reservation_validated',
                                receiver: User.admins_and_managers,
                                attached_object: slot_reservation.reservation
        return true
      end
      false
    end

    def invalidate(slot_reservation)
      if slot_reservation.update(is_valid: false)
        reservable = slot_reservation.reservation.reservable
        if reservable.is_a?(Event)
          reservable.update_nb_free_places
          reservable.save
        end
        Slots::PlacesCacheService.refresh(slot_reservation.slot)
        NotificationCenter.call type: 'notify_member_reservation_invalidated',
                                receiver: slot_reservation.reservation.user,
                                attached_object: slot_reservation.reservation
        NotificationCenter.call type: 'notify_admin_reservation_invalidated',
                                receiver: User.admins_and_managers,
                                attached_object: slot_reservation.reservation
        return true
      end
      false
    end
  end
end
