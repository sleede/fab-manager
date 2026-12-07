# frozen_string_literal: true

# Override the default Devise settings for emails notifications
class OverwrittenDeviseMailer < Devise::Mailer
  helper :application
  include Devise::Controllers::UrlHelpers
  default template_path: 'devise/mailer'
  default from: ->(*) { Setting.get('email_from') }

  def confirmation_instructions(record, token, opts = {})
    @email_change = opts[:to].present?
    opts = opts.merge(subject: I18n.t('devise.mailer.confirmation_instructions.change_subject')) if @email_change
    super(record, token, opts)
  end
end
