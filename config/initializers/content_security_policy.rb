# frozen_string_literal: true

require 'securerandom'
require 'browser_content_security_policy'

Rails.application.configure do
  config.action_dispatch.default_headers['Referrer-Policy'] = 'strict-origin'

  if Rails.env.development? && ENV['CSP_MODE'].nil?
    config.content_security_policy do |policy|
      policy.connect_src :self, :https, :wss, 'http://localhost:3035', 'ws://localhost:3035'
    end
  else
    mode = ENV.fetch('CSP_MODE', 'report-only')
    raise ArgumentError, 'CSP_MODE must be report-only or enforce' unless %w[report-only enforce].include?(mode)

    config.x.csp_origins = BrowserContentSecurityPolicy.configured_origins(ENV)
    config.content_security_policy_report_only = (mode == 'report-only')
    config.content_security_policy_nonce_generator = ->(_request) { SecureRandom.base64(24) }
    config.content_security_policy_nonce_directives = %w[script-src]
    config.content_security_policy do |policy|
      policy.default_src :none
      policy.base_uri :self
      policy.object_src :none
      policy.frame_ancestors :self
      policy.form_action :self
      policy.script_src :self
      policy.style_src :self
      policy.img_src :self, :data
      policy.font_src :self
      policy.connect_src :self
      policy.frame_src :self
    end
  end
end
