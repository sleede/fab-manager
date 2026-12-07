# frozen_string_literal: true

# API Controller to manage user's cart
class API::CartController < API::APIController
  include API::OrderConcern

  before_action :current_order, except: %i[create]
  before_action :ensure_order, except: %i[create]

  def create
    authorize :cart, :create?
    @order ||= Cart::FindOrCreateService.new(current_user).call(order_token)
    render 'api/orders/show'
  end

  def create_item
    authorize @current_order, policy_class: CartPolicy
    service = Cart::CreateCartItemService.new(@current_order)
    @item = service.create(params)
    if @item.save(**{ context: @current_order.order_items })
      render 'api/orders/item', status: :created
    else
      render json: @item.errors.full_messages, status: :unprocessable_entity
    end
  end

  def add_item
    authorize @current_order, policy_class: CartPolicy
    type = Cart::ResourceTypes.orderable(params[:orderable_type])
    @order = type.transaction do
      Cart::AddItemService.new.call(@current_order, addable(type), cart_params[:quantity])
    end
    render 'api/orders/show'
  end

  def remove_item
    authorize @current_order, policy_class: CartPolicy
    @order = Cart::RemoveItemService.new.call(@current_order, orderable)
    render 'api/orders/show'
  end

  def set_quantity
    authorize @current_order, policy_class: CartPolicy
    @order = Cart::SetQuantityService.new.call(@current_order, product_in_cart, cart_params[:quantity])
    render 'api/orders/show'
  end

  def set_offer
    authorize @current_order, :change_offer?, policy_class: CartPolicy
    authorize CartContext.new(@current_order.statistic_profile&.user_id, cart_params[:is_offered])
    @order = Cart::SetOfferService.new.call(@current_order, orderable, cart_params[:is_offered])
    render 'api/orders/show'
  end

  def refresh_item
    authorize @current_order, policy_class: CartPolicy
    @order = Cart::RefreshItemService.new.call(@current_order, product_in_cart)
    render 'api/orders/show'
  end

  def validate
    authorize @current_order, policy_class: CartPolicy
    @order_errors = Cart::CheckCartService.new.call(@current_order)
    render json: @order_errors
  end

  def set_customer
    authorize @current_order, policy_class: CartPolicy
    customer = User.find(params[:user_id])
    @order = Cart::SetCustomerService.new(current_user).call(@current_order, customer)
    render 'api/orders/show'
  end

  private

  def orderable
    orderable_in_cart(Cart::ResourceTypes.orderable(params[:orderable_type]))
  end

  def product_in_cart
    type = Cart::ResourceTypes.orderable(params[:orderable_type])
    raise ActiveRecord::RecordNotFound unless type == Product

    orderable_in_cart(type)
  end

  def orderable_in_cart(type)
    item_ids = @current_order.order_items.where(orderable_type: type.name).select(:orderable_id)
    type.where(id: item_ids).find(cart_params[:orderable_id])
  end

  # A custom item is saved before it is attached to an order. Use the same
  # customer and operator as creation, and exclude items already used in an order.
  def addable(type)
    return Product.active.find(cart_params[:orderable_id]) if type == Product

    customer_profile_id = @current_order.statistic_profile&.user&.invoicing_profile&.id
    raise ActiveRecord::RecordNotFound unless customer_profile_id && @current_order.operator_profile_id

    scope = type.where(customer_profile_id: customer_profile_id)
    scope = scope.where(operator_profile_id: @current_order.operator_profile_id) if type < CartItem::Reservation
    item = scope.lock.find(cart_params[:orderable_id])
    raise ActiveRecord::RecordNotFound if OrderItem.exists?(orderable_type: type.name, orderable_id: item.id)

    item
  end
end
