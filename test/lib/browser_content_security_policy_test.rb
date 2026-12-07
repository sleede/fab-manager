# frozen_string_literal: true

require 'test_helper'

class BrowserContentSecurityPolicyTest < ActiveSupport::TestCase
  test 'deployment additions accept exact origins per directive and reject unsafe or ambiguous entries' do
    origins = BrowserContentSecurityPolicy.configured_origins('CSP_IMG_ORIGINS' => 'https://images.example.test https://media.example.test:8443/')
    assert_equal %w[https://images.example.test https://media.example.test:8443], origins.fetch(:img_src)
    assert_empty origins.fetch(:script_src)
    %w[* https: unsafe-inline https://*.example.test https://name@media.example.test https://media.example.test/path
       https://media.example.test/?ticket=test http://media.example.test].each do |value|
      assert_raises(ArgumentError) { BrowserContentSecurityPolicy.configured_origins('CSP_SCRIPT_ORIGINS' => value) }
    end
  end

  test 'SSO form destinations use only the configured external identity origins' do
    oauth = OAuth2Provider.new(base_url: 'https://identity.example.test/api', authorization_endpoint: 'https://login.example.test/authorize?realm=workshop')
    oidc = OpenIdConnectProvider.new(issuer: 'https://oidc.example.test/realm', client__scheme: 'https', client__host: 'oidc.example.test',
                                     client__port: 443, client__authorization_endpoint: '/authorize')
    saml = SamlProvider.new(idp_sso_service_url: 'https://saml.example.test/idp')
    destinations = BrowserContentSecurityPolicy.sso_origins(AuthProvider.new(providable: oauth))
    assert_equal %w[https://identity.example.test https://login.example.test], destinations
    assert_equal ['https://oidc.example.test'], BrowserContentSecurityPolicy.sso_origins(AuthProvider.new(providable: oidc))
    assert_equal ['https://saml.example.test'], BrowserContentSecurityPolicy.sso_origins(AuthProvider.new(providable: saml))
    assert_empty BrowserContentSecurityPolicy.sso_origins(AuthProvider.new(providable: DatabaseProvider.new))
  end
end
