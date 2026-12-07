# frozen_string_literal: true

# Provider changes outlive database fixture rollbacks in the Rails process.
module AccountInvitationHelper
  extend ActiveSupport::Concern

  included do
    setup do
      @previous_invitation_provider = Rails.configuration.auth_provider
      Rails.configuration.auth_provider = AuthProvider.active
    end

    teardown do
      Rails.configuration.auth_provider = @previous_invitation_provider
    end
  end
end
