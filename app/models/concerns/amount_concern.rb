# frozen_string_literal: true

# Wallets and their transactions store integer cents and expose major units to the API.
module AmountConcern
  extend ActiveSupport::Concern

  included do
    validates :amount, numericality: { greater_than_or_equal_to: 0 }
  end

  def amount_in_cents
    self[:amount]
  end

  def amount
    amount_in_cents / 100.0 unless amount_in_cents.nil?
  end

  def amount=(amount)
    self[:amount] = amount.nil? ? nil : cents_for(amount)
  end

  private

  def cents_for(amount)
    (BigDecimal(amount.to_s) * 100).truncate
  end
end
