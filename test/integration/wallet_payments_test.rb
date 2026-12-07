# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'
require 'pay_zen/charge'

class WalletPaymentsTest < ActionDispatch::IntegrationTest
  # Amounts in this table are independent examples in cents.
  # Balance, basket, wallet debit, remaining balance, card charge.
  [
    [1999, 1999, 1999, 0, 0],
    [435, 500, 435, 0, 65],
    [820, 819, 819, 1, 0],
    [3330, 3331, 3330, 0, 1],
    [0, 1999, 0, 0, 1999],
    [1, 1, 1, 0, 0],
    [435, 0, 0, 435, 0]
  ].each do |balance, basket, debit, remaining, charge|
    test "checkout of #{basket} cents with #{balance} cents in the wallet" do
      order = prepare_order(basket, balance)
      user = order.user

      charges = capture_stripe_charges do
        post '/api/checkout/payment', params: { order_token: order.token, payment_id: 'pm_wallet_test' }.to_json, headers: default_headers
      end
      assert_response :success
      assert_equal 'paid', order.reload.state
      assert_equal charge, order.paid_total
      assert_equal remaining, user.wallet.reload[:amount]
      assert_equal debit, order.wallet_amount.to_i
      assert_equal(charge.zero? ? [] : [charge], charges.pluck(:amount))
      if charge.positive?
        assert_equal user.payment_gateway_object.gateway_object_id, charges.sole[:customer]
        assert_equal 'pm_wallet_test', charges.sole[:payment_method]
        assert_equal Setting.get('stripe_currency'), charges.sole[:currency]
      else
        assert_nil order.payment_gateway_object
      end
      if debit.positive?
        invoice = order.invoice
        assert_equal basket, invoice.total
        assert_equal debit, invoice.wallet_amount
        assert_equal order.wallet_transaction_id, invoice.wallet_transaction_id
        assert_equal debit, WalletTransaction.find(order.wallet_transaction_id)[:amount]
      else
        assert_nil order.wallet_transaction_id
      end
    end
  end

  test 'a wallet can exactly cover a discounted order' do
    order = prepare_order(1996, 1596)
    user = order.user

    charges = capture_stripe_charges do
      post '/api/checkout/payment',
           params: { order_token: order.token, coupon_code: 'REDUC20', payment_id: 'pm_wallet_test' }.to_json, headers: default_headers
    end
    assert_response :success
    assert_empty charges
    assert_equal 0, order.reload.paid_total
    assert_equal 1596, order.invoice.total
    assert_equal 1596, order.invoice.wallet_transaction[:amount]
    assert_equal 0, user.wallet.reload[:amount]
  end

  test 'member can pay for a reservation covered exactly by the wallet' do
    user, cart = machine_cart(820, 820)
    charges = capture_stripe_charges do
      post '/api/local_payment/confirm_payment', params: cart.to_json, headers: default_headers
    end
    assert_response :created
    assert_empty charges
    invoice = Invoice.find(json_response(response.body)[:id])
    assert_nil invoice.payment_gateway_object
    assert_equal 820, invoice.total
    assert_equal 820, invoice.wallet_amount
    assert_equal 820, invoice.wallet_transaction[:amount]
    assert_equal 0, user.wallet.reload[:amount]
  end

  test 'reservation sends only the uncovered cents to Stripe' do
    user, cart = machine_cart(435, 1999)
    charges = capture_stripe_charges do
      post '/api/stripe/confirm_payment', params: { payment_method_id: 'pm_wallet_test', cart_items: cart }.to_json, headers: default_headers
    end
    assert_response :created
    assert_equal [1564], charges.pluck(:amount)
    invoice = Invoice.find(json_response(response.body)[:id])
    assert_equal 1999, invoice.total
    assert_equal 435, invoice.wallet_amount
    assert_equal 435, invoice.wallet_transaction[:amount]
    assert_equal 0, user.wallet.reload[:amount]
  end

  test 'a covered reservation cannot start a new card charge' do
    user, cart = machine_cart(820, 820)
    charges = capture_stripe_charges do
      post '/api/stripe/confirm_payment', params: { payment_method_id: 'pm_wallet_test', cart_items: cart }.to_json, headers: default_headers
    end
    assert_empty charges
    assert_response :unprocessable_entity
    assert_equal 820, user.wallet.reload[:amount]
  end

  test 'PayZen requests a payment form only for uncovered cents' do
    user, cart = machine_cart(435, 1999)
    payload = { customer_id: user.id, cart_items: cart }.to_json
    client = PayZen::Charge.new
    amounts = []
    create = lambda do |params|
      amounts << params[:amount]
      { 'answer' => { 'formToken' => 'wallet-test' } }
    end
    PayZen::Charge.stub(:new, client) do
      client.stub(:create_payment, create) do
        post '/api/payzen/create_payment', params: payload, headers: default_headers
        assert_response :success
        assert_equal [1564], amounts
        assert_equal 'wallet-test', json_response(response.body)[:formToken]

        set_balance(user, 1999)
        post '/api/payzen/create_payment', params: payload, headers: default_headers
        assert_response :unprocessable_entity
        assert_equal [1564], amounts
        assert_equal 1999, user.wallet.reload[:amount]
      end
    end
  end

  test 'a reservation made by an operator charges the customer wallet' do
    user, cart = machine_cart(435, 1999)
    admin = users(:user1)
    login_as(admin, scope: :user)
    set_balance(admin, 3330)
    charges = capture_stripe_charges do
      post '/api/stripe/confirm_payment', params: { payment_method_id: 'pm_wallet_test', cart_items: cart }.to_json, headers: default_headers
    end
    assert_response :created
    assert_equal [1564], charges.pluck(:amount)
    assert_equal user.payment_gateway_object.gateway_object_id, charges.sole[:customer]
    assert_equal 3330, admin.wallet.reload[:amount]
    assert_equal 0, user.wallet.reload[:amount]
  end

  test 'a wallet credit and its refund invoice record the same cents' do
    user = User.find_by!(username: 'vlonchamp')
    set_balance(user, 0)
    login_as(users(:user1), scope: :user)
    put "/api/wallet/#{user.wallet.id}/credit", params: { amount: '33.30', avoir: true }
    assert_response :success
    assert_equal 33.30, json_response(response.body)[:amount]
    assert_equal 3330, user.wallet.reload[:amount]
    credit = user.wallet.wallet_transactions.last
    assert_equal 3330, credit[:amount]
    assert_equal 3330, credit.invoice_item.amount
    assert_equal 3330, credit.original_invoice.total
  end

  test 'a decimal credit truncates fractions of a cent at the API boundary' do
    user = User.find_by!(username: 'vlonchamp')
    set_balance(user, 0)
    login_as(users(:user1), scope: :user)
    put "/api/wallet/#{user.wallet.id}/credit", params: { amount: '4.3599999999999999999' }
    assert_response :success
    assert_equal 4.35, json_response(response.body)[:amount]
    assert_equal 435, user.wallet.wallet_transactions.last[:amount]
    assert_equal 435, user.wallet.reload[:amount]
  end

  test 'a payment schedule debits only its first installment and can simulate the same debit' do
    schedule = payment_schedules('payment_schedule_12')
    user = schedule.user
    set_balance(user, 3330)
    schedule.payment_schedule_items.first.update!(amount: 1999)
    assert_no_difference('WalletTransaction.count') { WalletService.debit_user_wallet(schedule, user, transaction: false) }
    assert_equal 1999, schedule.wallet_amount
    assert_nil schedule.wallet_transaction_id
    assert_equal 3330, user.wallet.reload[:amount]
    assert_difference('WalletTransaction.count') { WalletService.debit_user_wallet(schedule, user) }
    assert_equal 1999, schedule.wallet_transaction[:amount]
    assert_equal 1331, user.wallet.reload[:amount]
  end

  private

  def prepare_order(basket, balance)
    order = orders('order_18')
    login_as(order.user, scope: :user)
    item = order.order_items.sole
    item.orderable.update!(amount: basket)
    item.update!(amount: basket)
    order.update!(total: basket)
    set_balance(order.user, balance)
    order
  end

  def set_balance(user, cents)
    wallet = user.wallet
    wallet[:amount] = cents
    wallet.save!
    assert_equal cents, wallet.reload[:amount]
  end

  def machine_cart(balance, price)
    user = User.find_by!(username: 'vlonchamp')
    login_as(user, scope: :user)
    set_balance(user, balance)
    machine = Machine.find(6)
    machine.prices.find_by!(group_id: user.group_id, plan_id: nil, duration: 60).update!(amount: price)
    slot = availabilities('availability_4').slots.first
    cart = { customer_id: user.id, items: [{ reservation: { reservable_id: machine.id, reservable_type: 'Machine',
                                                            slots_reservations_attributes: [{ slot_id: slot.id }] } }] }
    [user, cart]
  end

  def capture_stripe_charges(&)
    charges = []
    create = lambda do |params, _options|
      charges << params
      Stripe::PaymentIntent.construct_from(id: 'pi_wallet_test', status: 'succeeded')
    end
    Stripe::PaymentIntent.stub(:create, create) do
      Stripe::PaymentIntent.stub(:update, nil, &)
    end
    charges
  end
end
