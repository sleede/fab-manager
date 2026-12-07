# frozen_string_literal: true

# Keep login, recovery and operational contacts bound to the verified address.
module EmailChangeConcern
  extend ActiveSupport::Concern

  included do
    after_update_commit :sync_gateway_email, if: :saved_change_to_email?
  end

  class_methods do
    # Serialize Devise's token lookup and consumption with replacements and concurrent clicks.
    def confirm_by_token(token)
      return super if token.blank?

      digest = Devise.token_generator.digest(self, :confirmation_token, token)
      transaction do
        lock.where(confirmation_token: [token, digest]).pick(:id)
        super
      end
    rescue ActiveRecord::RecordNotUnique
      # Another account can finish confirming the same address between validation and UPDATE.
      account = find_by(confirmation_token: [token, digest])
      raise unless account&.pending_reconfirmation? && exists?(email: account.unconfirmed_email)

      account.errors.add(:email, :taken)
      account
    end
  end

  def resend_confirmation_instructions
    with_lock do
      next unless active_recovery_address?(unconfirmed_email.presence || email)
      # #confirm would refuse this change. The initial confirmation stays available: linking
      # an account to SSO does not confirm it, and the link is then its only way to sign in.
      next if pending_reconfirmation? && email_managed_by_sso?

      super
    end
  end

  def confirm(args = {})
    return false if pending_reconfirmation? && !local_email_change_allowed?(unconfirmed_email)

    super
  end

  def email_managed_by_sso?
    return AuthProvider.external_authentication_active? if mapped_from_sso.to_s.split(',').include?('user.email')

    password_managed_by_sso?
  end

  def local_email_change_allowed?(address)
    return true if address.to_s.strip.downcase == email || !email_managed_by_sso?

    errors.add(:email, I18n.t('members.email_managed_by_sso'))
    false
  end

  private

  # The provider has authenticated this address. Discard outstanding local requests even
  # when it supplies the same address, so a later switch to local cannot revive them.
  def accept_sso_email
    discard_pending_local_email
    skip_reconfirmation! if will_save_change_to_email?
  end

  def discard_pending_local_email
    return unless pending_reconfirmation?

    self.unconfirmed_email = self.confirmation_token = self.confirmation_sent_at = nil
  end

  # Keep the existing initial registration policy. Only changes of address expire.
  def confirmation_period_expired?
    pending_reconfirmation? && super
  end

  def sync_gateway_email
    PaymentGatewayService.new.update_user_email(id)
  end
end
