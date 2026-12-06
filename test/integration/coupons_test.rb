# frozen_string_literal: true

require 'test_helper'

class CouponsTest < ActionDispatch::IntegrationTest
  def setup
    @admin = User.find_by(username: 'admin')
    @member = User.find_by(username: 'jdupond')
    @coupon = Coupon.first
  end

  test 'unauthenticated visitor cannot access coupons index or show' do
    get '/api/coupons', headers: default_headers
    assert_response :unauthorized

    get "/api/coupons/#{@coupon.id}", headers: default_headers
    assert_response :unauthorized
  end

  test 'regular member receives 403 forbidden on index and show' do
    login_as(@member, scope: :user)

    get '/api/coupons', headers: default_headers
    assert_response :forbidden

    get "/api/coupons/#{@coupon.id}", headers: default_headers
    assert_response :forbidden
  end

  test 'admin can list coupons with all five valid filters' do
    login_as(@admin, scope: :user)

    # 1. Default (no filter)
    get '/api/coupons', headers: default_headers
    assert_response :success
    data = json_response(response.body)
    refute_empty data
    assert data.first.key?(:total)
    assert_equal Coupon.count, data.first[:total]

    # 2. filter=all
    get '/api/coupons?filter=all', headers: default_headers
    assert_response :success
    data_all = json_response(response.body)
    assert_equal Coupon.count, data_all.first[:total]

    # 3. filter=active
    get '/api/coupons?filter=active', headers: default_headers
    assert_response :success
    data_active = json_response(response.body)
    active_count = Coupon.active.count(:all)
    expected_active = active_count.is_a?(Hash) ? active_count.size : active_count
    assert_equal expected_active, data_active.first[:total] if data_active.any?

    # 4. filter=disabled
    get '/api/coupons?filter=disabled', headers: default_headers
    assert_response :success
    data_disabled = json_response(response.body)
    assert_equal Coupon.disabled.count, data_disabled.first[:total] if data_disabled.any?

    # 5. filter=expired
    get '/api/coupons?filter=expired', headers: default_headers
    assert_response :success
    data_expired = json_response(response.body)
    assert_equal Coupon.expired.count, data_expired.first[:total] if data_expired.any?

    # 6. filter=sold_out
    get '/api/coupons?filter=sold_out', headers: default_headers
    assert_response :success
    data_sold_out = json_response(response.body)
    sold_count = Coupon.sold_out.count(:all)
    expected_sold = sold_count.is_a?(Hash) ? sold_count.size : sold_count
    assert_equal expected_sold, data_sold_out.first[:total] if data_sold_out.any?
  end

  test 'the last local day agrees across coupon status, admin lists and cart pricing' do
    login_as(@admin, scope: :user)

    with_dst_coupon do |coupon|
      [
        [Time.zone.local(2026, 10, 31, 23, 59, 59), true],
        [Time.zone.local(2026, 11, 1, 0), true],
        [Time.zone.local(2026, 11, 1, 12), true],
        [Time.zone.local(2026, 11, 1, 23, 59, 59), true],
        [Time.zone.local(2026, 11, 2, 0), false]
      ].each do |instant, usable|
        travel_to instant do
          assert_equal usable ? 'active' : 'expired', coupon.reload.status, instant.iso8601
          assert_equal usable, Coupon.active.exists?(id: coupon.id), instant.iso8601
          assert_equal !usable, Coupon.expired.exists?(id: coupon.id), instant.iso8601
          assert_equal usable, coupon.valid?, instant.iso8601
          assert_coupon_listing(coupon, 'active', included: usable)
          assert_coupon_listing(coupon, 'expired', included: !usable)
          assert_cart_price(coupon, usable: usable)
        end
      end
    end
  end

  test 'a positive UTC offset keeps the whole local last day' do
    Setting.set('payment_gateway', 'none', @admin)
    Time.use_zone('Asia/Tokyo') do
      coupon = travel_to Time.zone.local(2026, 10, 31, 12) do
        Coupon.create!(name: 'Positive offset test', code: 'TOKYO20', percent_off: 20, validity_per_user: 'forever',
                       valid_until: Time.zone.local(2026, 11, 1), active: true)
      end
      # The local last day starts on the previous UTC date: a UTC-midnight boundary would expire it early.
      [[Time.zone.local(2026, 11, 1, 0), true], [Time.zone.local(2026, 11, 1, 12), true],
       [Time.zone.local(2026, 11, 1, 23, 59, 59), true], [Time.zone.local(2026, 11, 2, 0), false]].each do |instant, usable|
        travel_to instant do
          assert_equal usable ? 'active' : 'expired', coupon.status, instant.iso8601
          assert_equal usable, Coupon.active.exists?(id: coupon.id), instant.iso8601
          assert_equal !usable, Coupon.expired.exists?(id: coupon.id), instant.iso8601
        end
      end
    end
  end

  test 'local checkout accepts the coupon before midnight and keeps enforcing the quota' do
    login_as(@admin, scope: :user)

    with_dst_coupon(max_usages: 1) do |coupon|
      travel_to Time.zone.local(2026, 11, 2, 0) do
        assert_checkout_rejected(coupon)
      end

      travel_to Time.zone.local(2026, 11, 1, 23, 59, 59) do
        assert_difference 'Invoice.count', 1 do
          post '/api/local_payment/confirm_payment', params: subscription_cart(coupon), as: :json
          assert_response :created
        end
        invoice = Invoice.find(json_response(response.body).fetch(:id))
        assert_equal coupon.id, invoice.coupon_id
        assert_equal 2400, invoice.total

        assert_equal 'sold_out', coupon.reload.status
        assert_not Coupon.active.exists?(id: coupon.id)
        assert_not Coupon.expired.exists?(id: coupon.id)
        assert_coupon_listing(coupon, 'active', included: false)
        assert_coupon_listing(coupon, 'sold_out')
        assert_checkout_rejected(coupon)
      end
    end
  end

  test 'no expiration date stays usable while an administrator can still disable a coupon' do
    login_as(@admin, scope: :user)
    coupon = coupons(:twentyp)
    travel_to Time.zone.local(2030, 6, 10, 12) do
      assert_nil coupon.valid_until
      assert_equal 'active', coupon.status
      assert Coupon.active.exists?(id: coupon.id)
      assert_not Coupon.expired.exists?(id: coupon.id)
      assert_coupon_listing(coupon, 'active')
      assert_cart_price(coupon, usable: true)

      coupon.update!(active: false)
      assert_equal 'disabled', coupon.status
      assert_not Coupon.active.exists?(id: coupon.id)
      assert_not Coupon.expired.exists?(id: coupon.id)
      assert_coupon_listing(coupon, 'disabled')
      assert_cart_price(coupon, usable: false)
    end
  end

  test 'admin can view coupon show' do
    login_as(@admin, scope: :user)

    get "/api/coupons/#{@coupon.id}", headers: default_headers
    assert_response :success
    data = json_response(response.body)
    assert_equal @coupon.code, data[:code]
  end

  test 'rejects arbitrary class methods and unknown filters with 400 bad request without side effects' do
    login_as(@admin, scope: :user)

    initial_coupons_count = Coupon.count
    assert initial_coupons_count.positive?, 'Expected coupons to exist initially'

    # FM-03: Attempt destructive class method invocation
    get '/api/coupons?filter=delete_all', headers: default_headers
    assert_response :bad_request
    assert_equal initial_coupons_count, Coupon.count, 'Coupons should not be deleted'

    get '/api/coupons?filter=destroy_all', headers: default_headers
    assert_response :bad_request
    assert_equal initial_coupons_count, Coupon.count

    # Unknown filter name
    get '/api/coupons?filter=unknown_filter', headers: default_headers
    assert_response :bad_request

    # Non-string filter parameter
    get '/api/coupons?filter[]=', headers: default_headers
    assert_response :bad_request

    get '/api/coupons?filter[name]=all', headers: default_headers
    assert_response :bad_request
  end

  private

  def with_dst_coupon(max_usages: nil)
    Setting.set('payment_gateway', 'none', @admin)
    Time.use_zone('America/Toronto') do
      coupon = travel_to Time.zone.local(2026, 10, 31, 12) do
        Coupon.create!(name: 'Daylight saving test', code: 'DST20', percent_off: 20, validity_per_user: 'forever',
                       valid_until: Time.zone.local(2026, 11, 1), max_usages: max_usages, active: true)
      end
      yield coupon
    end
  end

  def assert_coupon_listing(coupon, filter, included: true)
    get '/api/coupons', params: { filter: filter }, as: :json
    assert_response :ok
    row = json_response(response.body).find { |entry| entry[:id] == coupon.id }
    if included
      assert_not_nil row, "Missing coupon from #{filter} at #{Time.current.iso8601}"
      assert_equal filter, row[:status]
    else
      assert_nil row, "Unexpected coupon in #{filter} at #{Time.current.iso8601}"
    end
  end

  def subscription_cart(coupon)
    { customer_id: @member.id, items: [{ subscription: { plan_id: Plan.find_by!(slug: 'mensuel').id } }],
      coupon_code: coupon.code, payment_method: 'cash' }
  end

  def assert_cart_price(coupon, usable:)
    post '/api/prices/compute', params: subscription_cart(coupon), as: :json
    assert_response :ok
    price = json_response(response.body)
    expected_errors = usable ? {} : { coupon: ['invalid coupon'] }
    assert_equal expected_errors, price[:errors]
    assert_equal 30, price[:price_without_coupon]
    assert_equal usable ? 24 : 30, price[:price]
  end

  def assert_checkout_rejected(coupon)
    assert_no_difference 'Invoice.count' do
      post '/api/local_payment/confirm_payment', params: subscription_cart(coupon), as: :json
    end
    assert_response :unprocessable_entity
    assert_equal ['invalid coupon'], json_response(response.body)[:coupon]
  end
end
