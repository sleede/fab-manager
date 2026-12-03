# frozen_string_literal: true

# Maps public cart and pack type names to the models each action can use.
module Cart::ResourceTypes
  ORDERABLES = {
    'Product' => Product,
    'CartItem::Subscription' => CartItem::Subscription,
    'CartItem::MachineReservation' => CartItem::MachineReservation,
    'CartItem::SpaceReservation' => CartItem::SpaceReservation,
    'CartItem::TrainingReservation' => CartItem::TrainingReservation,
    'CartItem::EventReservation' => CartItem::EventReservation,
    'CartItem::PrepaidPack' => CartItem::PrepaidPack,
    'CartItem::FreeExtension' => CartItem::FreeExtension
  }.freeze

  PRICEABLES = { 'Machine' => Machine, 'Space' => Space }.freeze
  RESERVABLES = { 'Machine' => Machine, 'Space' => Space, 'Training' => Training, 'Event' => Event }.freeze

  def self.orderable(value)
    lookup(ORDERABLES, value, classify: true)
  end

  def self.priceable(value)
    lookup(PRICEABLES, value, classify: true)
  end

  def self.find_reservable(value, id)
    raise ActiveRecord::RecordNotFound unless id.is_a?(Integer) || id.is_a?(String)

    lookup(RESERVABLES, value).find(id)
  end

  def self.lookup(types, value, classify: false)
    raise ActiveRecord::RecordNotFound unless value.is_a?(String)

    name = classify ? value.classify : value
    types.fetch(name.delete_prefix('::')) { raise ActiveRecord::RecordNotFound }
  end
  private_class_method :lookup
end
