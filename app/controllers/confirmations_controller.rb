# frozen_string_literal: true

# Devise controller to handle validation of email addresses
class ConfirmationsController < Devise::ConfirmationsController
  # The path used after confirmation.
  def after_confirmation_path_for(_resource_name, resource)
    signed_in_root_path(resource)
  end

  protected

  # A user entry that is not an object gets the generic answer of a blank address instead of a 500.
  def resource_params
    attributes = super
    attributes.is_a?(ActionController::Parameters) ? attributes : ActionController::Parameters.new
  end
end
