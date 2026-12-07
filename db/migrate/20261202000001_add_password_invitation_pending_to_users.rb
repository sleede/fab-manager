# frozen_string_literal: true

# Track password setup separately from email confirmation and administrative approval.
class AddPasswordInvitationPendingToUsers < ActiveRecord::Migration[7.0]
  def change
    add_column :users, :password_invitation_pending, :boolean, default: false, null: false
  end
end
