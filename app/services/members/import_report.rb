# frozen_string_literal: true

# Older reports contain complete CSV rows and exception messages. Preserve only the operation summary.
class Members::ImportReport
  ERRORS = %w[invalid_source invalid_report source_missing source_expired processing_failed not_authorized].freeze

  def self.legacy(results)
    number = 1
    Array(YAML.safe_load(results, permitted_classes: [Symbol])).map do |entry|
      if entry.is_a?(Hash) && entry[:row]
        { row: { number: number += 1 } }
      elsif entry.is_a?(Hash) && %w[create update].include?(entry[:status])
        operation = { status: entry[:status], result: entry[:result] == true }
        operation[:user] = entry[:user] if entry[:user].is_a?(Integer)
        operation
      elsif entry.is_a?(Hash) && ERRORS.include?(entry[:error])
        { error: entry[:error] }
      else
        { error: 'invalid_row' }
      end
    end
  rescue Psych::Exception
    [{ error: 'invalid_report' }]
  end
end
