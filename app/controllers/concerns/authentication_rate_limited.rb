# frozen_string_literal: true

# Apply limits to routed actions, including all supported request formats.
module AuthenticationRateLimited
  private

  def submitted_email
    user = params[:user]
    normalized_email(user[:email]) if user.is_a?(ActionController::Parameters)
  end

  def normalized_email(value)
    value.strip.downcase if value.is_a?(String)
  end

  def throttle_authentication(operation, identifier = nil)
    identifier = yield if block_given?
    wait = Rails.configuration.x.authentication_throttle.retry_after(operation, request, identifier)
    authentication_retry(:too_many_requests, wait) if wait.positive?
  rescue Redis::BaseError, ConnectionPool::TimeoutError
    authentication_retry(:service_unavailable, 5)
  end

  def authentication_retry(status, seconds)
    response.set_header('Retry-After', seconds.to_s)
    response.set_header('Cache-Control', 'no-store')
    locale = params[:locale].presence_in(I18n.available_locales.map(&:to_s)) || Rails.application.secrets.rails_locale
    message = I18n.t("authentication_throttle.#{status}", locale: locale, seconds: seconds)
    if request.format.html?
      render plain: message, status: status
    else
      render json: { error: message }, status: status
    end
  end
end
