# frozen_string_literal: true

# Validates the current period is strictly in the past
class PastPeriodValidator < ActiveModel::Validator
  def validate(record)
    return if record.document_range.end <= Time.current

    record.errors.add(:end_at, I18n.t('errors.messages.must_be_in_the_past'))
  end
end
