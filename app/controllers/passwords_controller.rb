# frozen_string_literal: true

# Devise controller used for the "forgotten password" feature and to check the current's user password
class PasswordsController < Devise::PasswordsController
  # POST /users/password.json
  def create
    self.resource = resource_class.send_reset_password_instructions(resource_params)
    yield resource if block_given?

    respond_with({}, location: after_sending_reset_password_instructions_path_for(resource_name)) if successfully_sent?(resource)
  end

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
    current_user.valid_password?(params[:password]) ? head(:ok) : head(:not_found)
  end
end
