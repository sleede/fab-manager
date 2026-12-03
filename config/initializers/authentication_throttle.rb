# frozen_string_literal: true

require 'authentication_throttle'

Rails.application.config.x.authentication_throttle = AuthenticationThrottle.new
