# frozen_string_literal: true

require 'ipaddr'
require 'openssl'
require 'sidekiq'

# Short, shared windows. Check all limits before charging any of them so a denied
# retry cannot extend a window or exhaust another client's allowance.
class AuthenticationThrottle
  DEFAULTS = {
    login: [180, 6, 24],
    recovery: [90, 3, 9],
    confirmation: [90, 3, 9],
    verify: [120, 6, 24],
    link: [180]
  }.freeze

  SCRIPT = <<~LUA
    local wait = 0
    for i, key in ipairs(KEYS) do
      if tonumber(redis.call('GET', key) or '0') >= tonumber(ARGV[i + 1]) then
        wait = math.max(wait, 1, math.ceil(redis.call('PTTL', key) / 1000))
      end
    end
    if wait == 0 then
      for _, key in ipairs(KEYS) do
        if redis.call('INCR', key) == 1 then redis.call('EXPIRE', key, ARGV[1]) end
      end
    end
    return wait
  LUA

  def initialize(namespace: "fabmanager:auth:v1:#{Rails.env}", env: ENV)
    @namespace = namespace
    @secret = Rails.application.key_generator.generate_key('authentication request counters', 32)
    @window = positive_integer(env.fetch('AUTH_RATE_WINDOW_SECONDS', 60))
    @limits = DEFAULTS.to_h do |operation, defaults|
      limits = defaults.zip(%w[IP PAIR ID]).map do |value, scope|
        positive_integer(env.fetch("AUTH_RATE_#{operation.upcase}_#{scope}", value))
      end
      [operation, limits]
    end
    @proxies = trusted_proxies(env['AUTH_RATE_TRUSTED_PROXIES'])
  end

  def retry_after(operation, request, identifier = nil)
    ip = client_ip(request)
    prefix = "#{@namespace}:#{operation}"
    keys = ["#{prefix}:ip:#{digest(ip)}"]
    if identifier.present?
      id = digest(identifier)
      keys << "#{prefix}:pair:#{digest("#{ip}/#{id}")}" << "#{prefix}:id:#{id}"
    end
    Sidekiq.redis { |redis| redis.eval(SCRIPT, keys: keys, argv: [@window, *@limits.fetch(operation)]) }
  end

  private

  def positive_integer(value)
    number = Integer(value.to_s, 10)
    raise ArgumentError, 'Authentication rate limits must be positive' unless number.positive?

    number
  end

  def digest(value)
    OpenSSL::HMAC.hexdigest('SHA256', @secret, value.to_s)
  end

  # Without a list, trust what Rails trusts for remote_ip: loopback and private networks, such as
  # the shipped nginx container. Otherwise every client behind it would share one allowance.
  def trusted_proxies(setting)
    return ActionDispatch::RemoteIp::TRUSTED_PROXIES if setting.blank?

    setting.split(',').map(&:strip).reject(&:empty?).map { |network| IPAddr.new(network) }
  end

  def client_ip(request)
    peer = address(request.get_header('REMOTE_ADDR'))
    return 'unknown' unless peer

    network(forwarded_client(request, peer))
  end

  # Walk back from the socket peer through trusted hops. A malformed hop keeps the last trusted address.
  def forwarded_client(request, peer)
    client = peer
    request.get_header('HTTP_X_FORWARDED_FOR').to_s.split(',', -1).reverse_each do |hop|
      break unless trusted?(client)

      forwarded = address(hop.strip)
      return client unless forwarded

      client = forwarded
    end
    client
  end

  # One IPv6 subscriber usually receives a whole /64: count it like a single IPv4 address.
  def network(address)
    address.ipv6? ? "#{address.mask(64)}/64" : address.to_s
  end

  def address(value)
    return if value.blank? || value.include?('/') || value.include?('%')

    IPAddr.new(value).native
  rescue IPAddr::InvalidAddressError
    nil
  end

  def trusted?(address)
    @proxies.any? { |network| network.include?(address) }
  end
end
