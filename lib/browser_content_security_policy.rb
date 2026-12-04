# frozen_string_literal: true

require 'uri'

# Browser integrations are scoped to the SPA document. API, errors and the SSO bridge
# have no reason to grant the SPA's translation compiler or payment scripts permission.
module BrowserContentSecurityPolicy
  DIRECTIVES = %i[script_src style_src connect_src frame_src img_src font_src form_action].freeze
  STRIPE_JS = ['https://js.stripe.com', 'https://*.js.stripe.com'].freeze
  VIDEOS = %w[https://www.youtube.com https://player.vimeo.com https://www.dailymotion.com].freeze
  GOOGLE_TAG = 'https://www.googletagmanager.com'

  def self.origin(value)
    uri = URI.parse(value.to_s)
    return unless uri.is_a?(URI::HTTP) && uri.host.present? && !uri.userinfo
    return unless uri.hostname.match?(/\A[a-z0-9.:-]+\z/i) && uri.port.between?(1, 65_535)
    return unless uri.is_a?(URI::HTTPS) || %w[localhost 127.0.0.1 ::1].include?(uri.hostname)

    uri.origin
  rescue URI::InvalidURIError
    nil
  end

  def self.configured_origins(env)
    DIRECTIVES.index_with do |directive|
      key = "CSP_#{directive.to_s.split('_').first.upcase}_ORIGINS"
      env.fetch(key, '').split.map do |entry|
        result = origin(entry)
        raise ArgumentError, "Expected an exact HTTPS origin in #{key}" unless result && [result, "#{result}/"].include?(entry)

        result
      end.uniq
    end
  end

  def self.sso_origins(provider)
    urls = case provider.providable_type
           when 'OAuth2Provider'
             [provider.providable.base_url, provider.providable.authorization_endpoint]
           when 'OpenIdConnectProvider'
             oidc = provider.providable
             [oidc.issuer, oidc.client__authorization_endpoint, "#{oidc.client__scheme}://#{oidc.client__host}:#{oidc.client__port}"]
           when 'SamlProvider'
             [provider.providable.idp_sso_service_url]
           else
             []
           end
    urls.filter_map { |url| origin(url) }.uniq
  end

  def self.application(policy, payzen:, provider:)
    # Nonced pack tags and the webpack runtime load application code. 'self'
    # would also authorize scripts from the user-writable /uploads/ tree.
    sources = {
      script_src: [:unsafe_eval, *STRIPE_JS], # messageformat 1.x compiles Angular ICU translations
      style_src: [:self, :unsafe_inline, 'https://fonts.googleapis.com'],
      font_src: [:self, :data, 'https://fonts.gstatic.com'],
      img_src: %i[self data blob],
      connect_src: [:self, 'https://api.stripe.com'],
      frame_src: [:self, *VIDEOS, *STRIPE_JS, 'https://hooks.stripe.com'],
      form_action: [:self, *sso_origins(provider)]
    }
    if (gateway = origin(payzen))
      %i[script_src style_src font_src img_src connect_src frame_src].each { |key| sources[key] << gateway }
    end
    optional_integrations(sources)
    sources.each do |directive, values|
      policy.public_send(directive, *(values + Rails.configuration.x.csp_origins.fetch(directive)).uniq)
    end
  end

  def self.optional_integrations(sources)
    if Setting.get('tracking_id').present?
      # Google's list for Analytics without advertising features; collection hosts vary by region.
      sources[:script_src] << GOOGLE_TAG
      sources[:img_src].concat([GOOGLE_TAG, 'https://*.google-analytics.com'])
      sources[:connect_src].concat([GOOGLE_TAG, 'https://*.google-analytics.com', 'https://*.google.com'])
    end
    # OpenLab lists projects of the whole network, with thumbnails hosted by each member instance.
    sources[:img_src] << :https if Setting.get('openlab_app_secret').present?
    sources[:img_src].concat(DoDoc.pluck(:url).filter_map { |url| origin(url) }) if Setting.get('dodoc_projects_module')
    if Setting.get('recaptcha_site_key').present?
      sources[:script_src].concat(%w[https://www.google.com/recaptcha/ https://www.gstatic.com/recaptcha/])
      sources[:frame_src].concat(%w[https://www.google.com/recaptcha/ https://recaptcha.google.com/recaptcha/])
      sources[:connect_src] << 'https://www.google.com/recaptcha/'
    end
    shortname = Setting.get('disqus_shortname').to_s
    if shortname.match?(/\A[a-z0-9][a-z0-9-]*\z/i)
      sources[:script_src].concat(["https://#{shortname}.disqus.com/embed.js", 'https://c.disquscdn.com'])
      sources[:frame_src] << 'https://disqus.com'
    end
    sources[:script_src] << 'https://syndication.twitter.com' if Setting.get('twitter_name').present?
    sources[:script_src] << 'https://cdn.crowdin.com' if Rails.env.staging? && Rails.application.secrets.enable_in_context_translation
  end
  private_class_method :optional_integrations
end
