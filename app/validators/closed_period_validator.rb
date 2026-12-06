# frozen_string_literal: true

# Accounting documents cannot be issued or backdated into a closed period.
class ClosedPeriodValidator < ActiveModel::Validator
  def validate(record)
    dates = []
    dates << (record.created_at || Time.current) if record.new_record?
    dates << record.avoir_date if record.is_a?(Avoir) && record.avoir_date
    return if dates.empty?

    # A local date is at most one day away from the UTC date: only nearby closures can match.
    days = dates.map { |date| date.utc.to_date }
    nearby = AccountingPeriod.where('start_at <= ? AND end_at >= ?', days.max + 2, days.min - 2)
    return unless nearby.any? { |period| dates.any? { |date| period.document_range.cover?(date) } }

    record.errors.add(:date, I18n.t('errors.messages.in_closed_period'))
  end
end
