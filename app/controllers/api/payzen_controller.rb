# frozen_string_literal: true

# API Controller for accessing PayZen API endpoints through the front-end app
class API::PayzenController < API::PaymentsController
  require 'pay_zen/client'
  require 'pay_zen/charge'
  require 'pay_zen/order'
  require 'pay_zen/token'
  require 'pay_zen/transaction'
  require 'pay_zen/helper'
  require 'pay_zen/service'

  def sdk_test
    authorize :payzen, :sdk_test?

    custom_mode = %i[base_url username password].any? { |k| params.key?(k) }

    if custom_mode
      unless params[:base_url].is_a?(String) && params[:base_url].present? &&
             params[:username].is_a?(String) && params[:username].present? &&
             params[:password].is_a?(String) && params[:password].present?
        render json: { error: 'Missing PayZen test parameters' }, status: :bad_request and return
      end

      target_url = params[:base_url]
      username = params[:username]
      password = params[:password]
    else
      target_url = Setting.get('payzen_endpoint')
      username = Setting.get('payzen_username')
      password = Setting.get('payzen_password')

      if target_url.blank? || username.blank? || password.blank?
        render json: { error: 'PayZen is not configured' }, status: :bad_request and return
      end
    end

    unless PayZen::Client.valid_url?(target_url)
      render json: { error: 'Invalid or untrusted PayZen endpoint' }, status: :bad_request and return
    end

    str = 'fab-manager'

    client = PayZen::Charge.new(base_url: target_url, username: username, password: password)
    res = client.sdk_test(str)

    @status = (res && res.dig('answer', 'value') == str)
  rescue SocketError, Net::OpenTimeout, Net::ReadTimeout, Errno::ECONNREFUSED,
         OpenSSL::SSL::SSLError, PayzenError, URI::InvalidURIError, JSON::ParserError
    @status = false
  end

  def create_payment
    cart = shopping_cart
    amount = debit_amount(cart)
    return render json: { error: 'No card payment is due' }, status: :unprocessable_entity if amount[:amount].zero?

    @id = PayZen::Helper.generate_ref(params[:cart_items], params[:customer_id])

    client = PayZen::Charge.new
    @result = client.create_payment(amount: PayZen::Service.new.payzen_amount(amount[:amount]),
                                    order_id: @id,
                                    customer: PayZen::Helper.generate_customer(params[:customer_id], current_user.id, params[:cart_items]))
  rescue PayzenError => e
    render json: e, status: :unprocessable_entity
  end

  def create_token
    @id = PayZen::Helper.generate_ref(params[:cart_items], params[:customer_id])
    client = PayZen::Charge.new
    @result = client.create_token(order_id: @id,
                                  customer: PayZen::Helper.generate_customer(params[:customer_id], current_user.id, params[:cart_items]))
  rescue PayzenError => e
    render json: e, status: :unprocessable_entity
  end

  def update_token
    schedule = PaymentSchedule.find(params[:payment_schedule_id])
    token = schedule.gateway_payment_mean
    @id = schedule.gateway_order.id
    @result = PayZen::Token.new.update(token.id,
                                       PayZen::Helper.generate_customer(schedule.user.id, current_user.id, schedule.to_cart),
                                       order_id: @id)
  rescue PayzenError => e
    render json: e, status: :unprocessable_entity
  end

  def check_cart
    cart = shopping_cart
    render json: cart.errors, status: :unprocessable_entity and return unless cart.valid?

    render json: { cart: 'ok' }, status: :ok
  end

  def check_hash
    @result = PayZen::Helper.check_hash(params[:algorithm], params[:hash_key], params[:hash], params[:data])
  end

  def confirm_payment
    render(json: { error: 'Bad gateway or online payment is disabled' }, status: :bad_gateway) and return unless PayZen::Helper.enabled?

    client = PayZen::Order.new
    order = client.get(params[:order_id], operation_type: 'DEBIT')

    cart = shopping_cart

    if order['answer']['transactions'].all? { |transaction| transaction['status'] == 'PAID' }
      render on_payment_success(params[:order_id], cart)
    else
      render json: order['answer'], status: :unprocessable_entity
    end
  rescue StandardError => e
    render json: e, status: :unprocessable_entity
  end

  def confirm_payment_schedule
    render(json: { error: 'Bad gateway or online payment is disabled' }, status: :bad_gateway) and return unless PayZen::Helper.enabled?

    client = PayZen::Transaction.new
    transaction = client.get(params[:transaction_uuid])
    order = PayZen::Order.new.get(params[:order_id])

    cart = shopping_cart

    if transaction['answer']['status'] == 'PAID' && order['answer']['transactions'].all? { |t| t['status'] == 'PAID' }
      render on_payment_success(params[:order_id], cart)
    else
      render json: transaction['answer'], status: :unprocessable_entity
    end
  rescue StandardError => e
    render json: e, status: :unprocessable_entity
  end

  private

  def on_payment_success(order_id, cart)
    super(order_id, 'PayZen::Order', cart)
  end
end
