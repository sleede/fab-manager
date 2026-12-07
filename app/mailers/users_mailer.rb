# frozen_string_literal: true

# Handle emails related to users accounts, at Devise level
class UsersMailer < BaseMailer
  # Action Mailer logs the entire encoded message at debug level during delivery.
  def self.deliver_mail(mail, &)
    return super unless ActionMailer::Base.logger

    ActionMailer::Base.logger.silence(Logger::INFO) { super }
  end

  def notify_user_account_created(user, legacy_password = nil)
    @user = user
    user.replace_legacy_invitation(legacy_password) if legacy_password.present?
    return unless prepare_link(user)

    mail(to: user.email, subject: t('users_mailer.notify_user_account_created.subject'))
  end

  private

  def prepare_link(user)
    return local_link('preview') if params&.fetch(:preview, false)

    user.with_lock do
      next unless user.password_invitation_pending?

      provider = AuthProvider.active
      if provider.providable_type != DatabaseProvider.name
        next unless user.auth_token?

        @migration_token = user.auth_token
        @invitation_url = "#{root_url}sso-redirect?#{Rack::Utils.build_query(auth_token: @migration_token)}"
        @invitation_label = I18n.t('users_mailer.notify_user_account_created.body.logon_or_login', PROVIDER: provider.name)
      elsif !user.password_managed_by_sso?
        local_link(user.issue_invitation_token)
      end
    end
  end

  def local_link(token)
    @invitation_help = I18n.t('users_mailer.notify_user_account_created.body.invitation_help',
                              hours: Devise.reset_password_within.in_hours.to_i, default: '')
    @invitation_label = I18n.t('devise.mailer.reset_password_instructions.action')
    @invitation_url = "#{root_url}#!/?#{Rack::Utils.build_query(reset_password_token: token)}"
  end
end
