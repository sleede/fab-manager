# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'

class ContentSecurityPolicyTest < ActionDispatch::IntegrationTest
  test 'sends one staged policy on API responses without the application script exceptions' do
    get '/api/machines', as: :json
    assert_response :ok
    directives = policy_directives
    assert_equal ["'self'"], directives.fetch('frame-ancestors')
    assert_equal ["'none'"], directives.fetch('object-src')
    assert_not_includes directives.fetch('script-src'), "'unsafe-eval'"
    assert_equal 'nosniff', response.headers['X-Content-Type-Options']
    assert_equal 'SAMEORIGIN', response.headers['X-Frame-Options']
    assert_equal 'strict-origin', response.headers['Referrer-Policy']
    assert_not directives.key?('report-uri')
  end

  test 'matches each page to a fresh nonce and keeps upload paths out of script sources' do
    nonces = 2.times.map do
      render_home
      sources = policy_directives.fetch('script-src')
      raw_nonce = sources.grep(/\A'nonce-/).sole.delete_prefix("'nonce-").delete_suffix("'")
      assert_operator Base64.strict_decode64(raw_nonce).bytesize, :>=, 16
      assert_not_includes sources, "'unsafe-inline'"
      assert_not_includes sources, "'self'"
      page = Nokogiri::HTML5(response.body)
      scripts = page.css('script').select { |tag| !tag['src'] || tag['src'].start_with?('/packs') }
      assert(scripts.any? { |tag| tag['src'] })
      assert(scripts.any? { |tag| !tag['src'] })
      assert_equal [raw_nonce], scripts.map { |tag| tag['nonce'] }.uniq
      raw_nonce
    end
    assert_not_equal(*nonces)
  end

  test 'allows the configured PayZen origin only in the application directives that use it' do
    Setting.set('payzen_endpoint', 'https://payment.example.test/shop')
    render_home
    directives = policy_directives
    %w[script-src style-src connect-src frame-src img-src font-src].each do |directive|
      assert_includes directives.fetch(directive), 'https://payment.example.test'
    end
    assert_not_includes directives.fetch('form-action'), 'https://payment.example.test'
    assert_not_includes directives.fetch('script-src'), '*'
  end

  test 'the SSO bridge pairs its nonced script with the form destinations of the active provider' do
    config_path = Rails.root.join('config/auth_provider.yml')
    previous_file = config_path.binread if config_path.exist?
    previous_provider = Rails.configuration.auth_provider
    provider = AuthProvider.create!(name: 'Bridge fixture', providable_type: 'OAuth2Provider',
                                    providable_attributes: { base_url: 'https://identity.example.test/api', token_endpoint: '/token',
                                                             authorization_endpoint: 'https://login.example.test/authorize',
                                                             client_id: 'fixture', client_secret: 'fixture',
                                                             profile_url: 'https://identity.example.test/profile' },
                                    auth_provider_mappings_attributes: [{ api_data_type: 'json', api_endpoint: 'https://identity.example.test/user',
                                                                          api_field: 'id', local_field: 'uid', local_model: 'user' }])
    AuthProvider.active.update!(status: 'previous')
    provider.update!(status: 'active')

    status, html, request = sso_bridge(auth_token: 'fixture-token')
    assert_equal 200, status
    nonce = request.content_security_policy_nonce
    # The header that the policy middleware builds for this response.
    directives = request.content_security_policy.build(request, nonce, request.content_security_policy_nonce_directives)
                        .split('; ').to_h { |value| [value.split.first, value.split.drop(1)] }
    page = Nokogiri::HTML5(html)
    assert_equal([nonce], page.css('script').map { |tag| tag['nonce'] })
    assert_includes directives.fetch('script-src'), "'nonce-#{nonce}'"
    assert_not_includes directives.fetch('script-src'), "'unsafe-eval'"
    assert_match %r{/users/auth/oauth2-bridge-fixture\?auth_token=fixture-token\z}, page.at_css('form#redirect-form')['action']
    assert_equal ["'self'", 'https://identity.example.test', 'https://login.example.test'], directives.fetch('form-action')
  ensure
    Rails.configuration.auth_provider = previous_provider
    previous_file ? config_path.binwrite(previous_file) : FileUtils.rm_f(config_path)
  end

  test 'optional integrations widen only the application directives their browser code uses' do
    render_home
    assert_not_includes policy_directives.fetch('img-src'), 'https:'

    Setting.set('tracking_id', 'G-FIXTURE')
    Setting.set('openlab_app_secret', 'fixture-secret')
    Setting.set('dodoc_projects_module', true)
    DoDoc.create!(name: 'Fixture DoDoc', url: 'https://dodoc.example.test:8443/api')
    render_home
    directives = policy_directives
    assert_includes directives.fetch('script-src'), 'https://www.googletagmanager.com'
    assert_includes directives.fetch('img-src'), 'https://*.google-analytics.com'
    assert_includes directives.fetch('connect-src'), 'https://*.google-analytics.com'
    # Network project thumbnails are served by every OpenLab member instance.
    assert_includes directives.fetch('img-src'), 'https:'
    assert_includes directives.fetch('img-src'), 'https://dodoc.example.test:8443'
    %w[script-src connect-src frame-src].each { |directive| assert_not_includes directives.fetch(directive), 'https:' }

    get '/api/machines', as: :json
    assert_not_includes policy_directives.fetch('img-src'), 'https:'
  end

  private

  # The bridge route is drawn at boot only when an SSO provider is active, and building
  # another middleware stack would rebind shared middleware, so the action is called directly.
  def sso_bridge(query)
    previous = ENV.values_at('DEFAULT_PROTOCOL', 'DEFAULT_HOST')
    ENV['DEFAULT_PROTOCOL'] ||= 'http'
    ENV['DEFAULT_HOST'] ||= 'localhost:5000'
    env = Rack::MockRequest.env_for("http://www.example.com/sso-redirect?#{query.to_query}")
                           .merge(Rails.application.env_config, 'rack.session' => ActionController::TestSession.new)
    status, _headers, body = ApplicationController.action(:sso_redirect).call(env)
    html = +''
    body.each { |part| html << part }
    [status, html, ActionDispatch::Request.new(env)]
  ensure
    ENV['DEFAULT_PROTOCOL'], ENV['DEFAULT_HOST'] = previous
  end

  def render_home
    manifest_lookup = ->(name, type:) { ["/packs/#{name}.#{type == :javascript ? 'js' : 'css'}"] }
    Webpacker.instance.manifest.stub(:lookup_pack_with_chunks!, manifest_lookup) { get '/' }
    assert_response :ok
  end

  def policy_directives
    headers = %w[Content-Security-Policy Content-Security-Policy-Report-Only]
    header = ENV['CSP_MODE'] == 'enforce' ? headers.first : headers.last
    assert_nil response.headers[(headers - [header]).first]
    assert_predicate response.headers[header], :present?
    response.headers.fetch(header).split('; ').to_h do |value|
      directive, *sources = value.split
      [directive, sources]
    end
  end
end
