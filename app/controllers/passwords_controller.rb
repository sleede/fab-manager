# frozen_string_literal: true

# Devise controller used for the "forgotten password" feature and to check the current's user password
class PasswordsController < Devise::PasswordsController
  prepend_before_action(only: :create) { throttle_authentication(:recovery, submitted_email) }
  prepend_before_action(only: :update) { throttle_authentication(:link) }
  prepend_before_action(only: :verify) { throttle_authentication(:verify) { current_user&.id } }

  def update
    super do |account|
      # Password setup can finish before email confirmation. Devise's automatic sign-in
      # would turn that successful setup into a 401 for the holder.
      accepted = account.saved_change_to_password_invitation_pending?(from: true, to: false)
      if accepted && account.errors.empty? && !account.active_for_authentication?
        set_flash_message!(:notice, :updated_not_active)
        return respond_to do |format|
          format.json { render json: { sign_in_required: true } }
          format.any { redirect_to new_session_path(resource_name) }
        end
      end
    end
  end

  # POST /password/verify
  def verify
    return head :unauthorized unless current_user

    current_user.valid_password?(params[:password]) ? head(:ok) : head(:not_found)
  end

  protected

  # A user entry that is not an object gets the generic answer of a blank address instead of a 500.
  def resource_params
    attributes = super
    attributes.is_a?(ActionController::Parameters) ? attributes : ActionController::Parameters.new
  end
end
