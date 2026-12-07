# frozen_string_literal: true

# Handling a new user registration through the sign-up modal
class RegistrationsController < Devise::RegistrationsController
  before_action(only: :update) { throttle_authentication(:verify) { current_user&.id } }

  # POST /users.json
  def create
    # Is public registration allowed?
    unless Setting.get('public_registrations')
      render json: { errors: { signup: [t('errors.messages.registration_disabled')] } }, status: :forbidden and return
    end

    # first check the recaptcha
    check = RecaptchaService.verify(params[:user][:recaptcha])
    render json: check['error-codes'], status: :unprocessable_entity and return unless check['success']

    # then create the user
    build_resource(sign_up_params)

    resource_saved = resource.save
    yield resource if block_given?
    if resource_saved
      if resource.active_for_authentication?
        set_flash_message :notice, :signed_up if is_flashing_format?

        sign_up(resource_name, resource) unless Setting.get('confirmation_required')
        respond_with resource, location: after_sign_up_path_for(resource)
      else
        set_flash_message :notice, :"signed_up_but_#{resource.inactive_message}" if is_flashing_format?
        expire_data_after_sign_in!
        respond_with resource, location: after_inactive_sign_up_path_for(resource)
      end
    else
      clean_up_passwords resource
      respond_with resource
    end
  end

  protected

  # Devise's account update must apply the same SSO rules as the members API.
  def update_resource(resource, params)
    return false if params.key?(:email) && !resource.local_email_change_allowed?(params[:email])

    if params[:password].present? && resource.password_managed_by_sso?
      resource.errors.add(:password, I18n.t('members.cannot_change_sso_password'))
      return false
    end

    super
  end
end
