# frozen_string_literal: true

class UsersMailerPreview < ActionMailer::Preview
  def notify_user_account_created
    UsersMailer.with(preview: true).notify_user_account_created(User.first)
  end
end
