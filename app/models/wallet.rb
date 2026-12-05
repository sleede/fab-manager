# frozen_string_literal: true

# user's virtual wallet which can be credited by an admin
# all subsequent user's transactions will charge the wallet, as the default payment mean, if the wallet amount > 0
# if the wallet amount is not sufficient, a secondary payment mean will be requested (card or cash, depending on the login context)
class Wallet < ApplicationRecord
  include AmountConcern

  belongs_to :invoicing_profile
  has_many :wallet_transactions, dependent: :destroy

  validates :invoicing_profile, presence: true

  delegate :user, to: :invoicing_profile

  def debit_amount_in_cents(total_in_cents)
    [amount_in_cents, total_in_cents].min
  end

  def credit(amount)
    return false unless amount.is_a?(Numeric) && amount.finite? && amount >= 0

    self[:amount] += cents_for(amount)
    save
  end

  def debit(amount)
    return false unless amount.is_a?(Numeric) && amount.finite? && amount >= 0

    self[:amount] -= cents_for(amount)
    save
  end
end
