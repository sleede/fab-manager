# frozen_string_literal: true

require 'test_helper'

class ResourceTypesTest < ActionDispatch::IntegrationTest
  setup do
    @member = users(:user2)
    @order = Cart::FindOrCreateService.new(@member).call(nil)
    @product = products('product_11')
    login_as(@member, scope: :user)
    get '/api/members/current', as: :json
    assert_response :ok
    @exception_options = Rails.application.env_config.slice('action_dispatch.show_exceptions', 'action_dispatch.show_detailed_exceptions')
    Rails.application.env_config.merge!('action_dispatch.show_exceptions' => true, 'action_dispatch.show_detailed_exceptions' => false)
  end

  teardown do
    Rails.application.env_config.merge!(@exception_options)
  end

  test 'cart operations preserve product representations and leave the resource where it belongs' do
    modify_cart('add_item', 'products', @product.id, quantity: 1)
    assert_response :ok
    modify_cart('set_quantity', 'product', @product.id, quantity: 2)
    assert_response :ok
    assert_equal 2, @order.order_items.sole.quantity

    @product.update!(amount: @product.amount + 100)
    modify_cart('refresh_item', 'Product', @product.id)
    assert_response :ok
    assert_equal @product.amount, @order.order_items.sole.amount

    modify_cart('remove_item', 'Product', @product.id)
    assert_response :ok
    assert_empty @order.order_items.reload
  end

  test 'unusable orderable types and missing ids produce a controlled JSON response' do
    ['UnavailableItem', '', nil, ['Product'], { type: 'Product' }, 1].each do |type|
      modify_cart('add_item', type, @product.id, quantity: 1)
      assert_missing_resource
    end
    modify_cart('add_item', 'Plan', Plan.first.id, quantity: 1)
    assert_missing_resource
    modify_cart('add_item', 'Machine', Machine.first.id, quantity: 1)
    assert_missing_resource
    modify_cart('add_item', 'Product', -1, quantity: 1)
    assert_missing_resource
    modify_cart('add_item', 'Product', [@product.id], quantity: 1)
    assert_missing_resource
    assert_empty @order.order_items.reload
  end

  test 'cart item operations are scoped to the cart and its customer' do
    other = users(:user3)
    other_pack = CartItem::PrepaidPack.create!(customer_profile: other.invoicing_profile, prepaid_pack: PrepaidPack.first)
    modify_cart('add_item', 'CartItem::PrepaidPack', other_pack.id, quantity: 1)
    assert_missing_resource

    own_pack = CartItem::PrepaidPack.create!(customer_profile: @member.invoicing_profile, prepaid_pack: PrepaidPack.first)
    modify_cart('add_item', 'cart_item/prepaid_packs', own_pack.id, quantity: 1)
    assert_response :ok
    modify_cart('add_item', 'CartItem::PrepaidPack', own_pack.id, quantity: 1)
    assert_missing_resource

    modify_cart('set_quantity', 'CartItem::PrepaidPack', own_pack.id, quantity: 2)
    assert_missing_resource
    modify_cart('refresh_item', 'CartItem::PrepaidPack', own_pack.id)
    assert_missing_resource

    # A reservation prepared by staff for this member keeps staff as operator: not for the member's own cart.
    staff_reservation = CartItem::MachineReservation.new(customer_profile: @member.invoicing_profile, reservable: Machine.first,
                                                         operator_profile: users(:user1).invoicing_profile)
    staff_reservation.save!(validate: false)
    modify_cart('add_item', 'CartItem::MachineReservation', staff_reservation.id, quantity: 1)
    assert_missing_resource

    foreign_cart = Cart::FindOrCreateService.new(other).call(nil)
    foreign_line = foreign_cart.order_items.create!(orderable: @product, amount: @product.amount, quantity: 1)
    modify_cart('remove_item', 'Product', @product.id)
    assert_missing_resource
    modify_cart('set_offer', 'Product', @product.id, order_token: foreign_cart.token, is_offered: false)
    assert_response :forbidden
    assert_equal @product, foreign_line.reload.orderable
  end

  test 'reservation creation and legacy price computation reject types outside their shared contract' do
    ['UnavailableItem', 'Product', '', nil, ['Machine'], { type: 'Machine' }, 1].each do |type|
      item = { reservation: { reservable_type: type, reservable_id: 1 } }
      post '/api/cart/create_item', params: { order_token: @order.token, **item }, as: :json
      assert_missing_resource
      post '/api/prices/compute', params: { customer_id: @member.id, items: [item] }, as: :json
      assert_missing_resource
    end
    [-1, [Machine.first.id]].each do |id|
      item = { reservation: { reservable_type: 'Machine', reservable_id: id } }
      post '/api/cart/create_item', params: { order_token: @order.token, **item }, as: :json
      assert_missing_resource
      post '/api/prices/compute', params: { customer_id: @member.id, items: [item] }, as: :json
      assert_missing_resource
    end
  end

  test 'cart item creation treats any attribute shape other than an object as a missing resource' do
    %w[subscription reservation prepaid_pack free_extension].each do |key|
      ['Machine', [1], 1].each do |value|
        post '/api/cart/create_item', params: { order_token: @order.token, key => value }, as: :json
        assert_missing_resource
      end
    end
  end

  test 'pack filters preserve aliases, optional unfiltered results and member scope' do
    machine_pack = PrepaidPack.first
    space_pack = PrepaidPack.create!(priceable: Space.first, group: @member.group, amount: 1000, minutes: 120)
    other = users(:user3)
    own_machine = StatisticProfilePrepaidPack.create!(statistic_profile: @member.statistic_profile, prepaid_pack: machine_pack)
    own_space = StatisticProfilePrepaidPack.create!(statistic_profile: @member.statistic_profile, prepaid_pack: space_pack)
    foreign_pack = StatisticProfilePrepaidPack.create!(statistic_profile: other.statistic_profile, prepaid_pack: machine_pack)

    { 'Machine' => own_machine, 'machines' => own_machine, 'Space' => own_space, 'spaces' => own_space }.each do |name, pack|
      get '/api/user_packs', params: { user_id: other.id, priceable_type: name, priceable_id: pack.prepaid_pack.priceable_id }
      assert_response :ok
      assert_equal [pack.id], response.parsed_body.pluck('id')
    end

    get '/api/user_packs', params: { user_id: other.id, history: true }
    assert_response :ok
    assert_equal [own_machine.id, own_space.id].sort, response.parsed_body.pluck('id').sort

    login_as(users(:user1), scope: :user)
    get '/api/user_packs', params: { user_id: other.id, priceable_type: 'Machine', priceable_id: machine_pack.priceable_id }
    assert_response :ok
    assert_equal [foreign_pack.id], response.parsed_body.pluck('id')
  end

  test 'pack filters reject non-text, unsupported types and missing records' do
    ['UnavailableItem', '', ['Machine'], { type: 'Machine' }].each do |type|
      get '/api/user_packs', params: { priceable_type: type, priceable_id: 1 }
      assert_missing_resource
    end
    get '/api/user_packs', params: { priceable_type: 'Product', priceable_id: @product.id }
    assert_missing_resource
    get '/api/user_packs', params: { priceable_type: 'Training', priceable_id: Training.first.id }
    assert_missing_resource
    get '/api/user_packs', params: { priceable_id: 1 }
    assert_missing_resource
    get '/api/user_packs', params: { priceable_type: 'Machine', priceable_id: -1 }
    assert_missing_resource
  end

  test 'a member can pay for a pack from their wallet and retrieve it through the pack API' do
    pack = PrepaidPack.first
    pack.update!(group: @member.group)
    @member.wallet.update!(amount: pack.amount / 100.0)
    assert_difference -> { StatisticProfilePrepaidPack.where(statistic_profile: @member.statistic_profile, prepaid_pack: pack).count }, 1 do
      post '/api/local_payment/confirm_payment', params: { customer_id: @member.id, items: [{ prepaid_pack: { id: pack.id } }] }, as: :json
      assert_response :created
    end
    assert_equal 0, @member.wallet.reload.amount
    get '/api/user_packs', params: { priceable_type: 'Machine', priceable_id: pack.priceable_id }
    assert_response :ok
    purchased = StatisticProfilePrepaidPack.find_by!(statistic_profile: @member.statistic_profile, prepaid_pack: pack)
    assert_includes response.parsed_body.pluck('id'), purchased.id
  end

  private

  def modify_cart(action, type, id, **options)
    put "/api/cart/#{action}", params: { order_token: @order.token, orderable_type: type, orderable_id: id, **options }, as: :json
  end

  def assert_missing_resource
    assert_response :not_found
    assert_equal 404, response.parsed_body['status']
  end
end
