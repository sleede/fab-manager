# frozen_string_literal: true

require 'test_helper'
require 'helpers/account_invitation_helper'
require 'minitest/mock'
require 'stripe/helper'

class StripeWorkerTest < ActiveSupport::TestCase
  include AccountInvitationHelper

  test 'retries synchronize the current verified address and never the pending address' do
    member = users(:user2)
    original = member.email
    requested = 'fm20-stripe@example.test'
    customer = member.payment_gateway_object || member.build_payment_gateway_object
    customer.update!(gateway_object_type: 'Stripe::Customer', gateway_object_id: 'cus_fm20_synthetic')
    member.update!(email: requested)

    updates = []
    Stripe::Helper.stub(:enabled?, true) do
      Stripe::Customer.stub(:update, ->(id, attrs, _options) { updates << [id, attrs.fetch(:email)] }) do
        worker = StripeWorker.new
        worker.perform('update_customer_email', member.id)
        assert_empty User.confirm_by_token(member.reload.confirmation_token).errors
        2.times { worker.perform('update_customer_email', member.id) }
      end
    end
    assert_equal [original, requested, requested].map { |email| ['cus_fm20_synthetic', email] }, updates
  end
end
