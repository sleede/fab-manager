# frozen_string_literal: true

# Password setup is independent of role, administrative approval and email confirmation.
module AccountInvitationConcern
  extend ActiveSupport::Concern

  included do
    after_create_commit :enqueue_account_invitation, if: :password_invitation_pending?
  end

  def prepare_account_invitation
    self.password = self.password_confirmation = SecurePassword.generate
    self.password_invitation_pending = true
    return if provider.present? && provider != DatabaseProvider.name

    self.auth_token ||= Devise.friendly_token if AuthProvider.active.providable_type != DatabaseProvider.name
  end

  def enqueue_account_invitation
    UsersMailer.notify_user_account_created(self).deliver_later
  end

  def send_reset_password_instructions
    return unless active_recovery_address?

    return if password_managed_by_sso? && !password_invitation_pending?
    return super unless password_invitation_pending?

    pending = with_lock do
      next false unless password_invitation_pending? && active_recovery_address?
      # The existing migration invitation may be resent, but never a local reset under SSO.
      next false if password_managed_by_sso? && (auth_token.blank? || AuthProvider.active.providable_type == DatabaseProvider.name)

      clear_reset_password_token
      save!(validate: false)
    end
    enqueue_account_invitation if pending
  end

  # A delayed pre-upgrade job must never overwrite a password already changed by the holder.
  def replace_legacy_invitation(password)
    with_lock do
      next if password_invitation_pending? || !valid_password?(password)

      prepare_account_invitation
      save!(validate: false)
    end
  end

  def issue_invitation_token
    set_reset_password_token
  end

  class_methods do
    # Serialize Devise's validation and consumption with resends and concurrent clicks.
    def reset_password_by_token(attributes = {})
      digest = Devise.token_generator.digest(self, :reset_password_token, attributes[:reset_password_token])
      transaction do
        lock.where(reset_password_token: digest).pick(:id) if digest.present?
        super
      end
    end
  end
end
