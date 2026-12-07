# frozen_string_literal: true

require 'integrity/checksum'
require 'version'
require 'zip'

# AccountingPeriod is a period of N days (N > 0) which as been closed by an admin
# to prevent writing new accounting lines (invoices & refunds) during this period of time.
class AccountingPeriod < ApplicationRecord
  # Existing closures used UTC calendar dates. Only new closures capture the Fab Lab zone.
  attribute :boundary_time_zone, :string, default: -> { Time.zone.tzinfo.name }
  attr_readonly :boundary_time_zone

  before_destroy { false }
  before_update { false }
  before_create :compute_totals
  after_commit :archive_closed_data, on: [:create]

  validates :start_at, :end_at, :closed_at, presence: true
  with_options if: -> { start_at && end_at } do
    validates_with DateRangeValidator
    validates_with DurationValidator
    validates_with PastPeriodValidator
    validates_with PeriodOverlapValidator
    validates_with PeriodIntegrityValidator
  end

  belongs_to :user, class_name: 'User', foreign_key: 'closed_by', inverse_of: :accounting_periods

  def delete
    false
  end

  # Local midnights in the closing zone; a date shared with an adjacent closure keeps the instant
  # fixed by whichever was closed first, so documents are never skipped or archived twice.
  def document_range
    boundary(start_at, end_at: start_at.prev_day)...boundary(end_at.next_day, start_at: end_at.next_day)
  end

  def invoices
    Invoice.where(created_at: document_range)
  end

  def payment_schedules
    PaymentSchedule.where(created_at: document_range)
  end

  def invoices_with_vat(invoices)
    vat_service = VatHistoryService.new
    invoices.map do |i|
      vat_rate_group = {}
      i.invoice_items.each do |item|
        vat_type = item.invoice_item_type
        vat_rate_group[vat_type] = vat_service.invoice_item_vat(item) / 100.0 unless vat_rate_group[vat_type]
      end
      { invoice: i, vat_rate: vat_rate_group }
    end
  end

  def archive_folder
    dir = "accounting/#{id}"
    dir = "test/fixtures/files/accounting/#{id}" if Rails.env.test?

    # create directory if it doesn't exists (accounting)
    FileUtils.mkdir_p dir
    dir
  end

  def archive_file
    "#{archive_folder}/#{start_at.iso8601}_#{end_at.iso8601}.zip"
  end

  def archive_json_file
    "#{start_at.iso8601}_#{end_at.iso8601}.json"
  end

  def check_footprint
    footprint == compute_footprint
  end

  def previous_period
    AccountingPeriod.where('closed_at < ?', closed_at).order(closed_at: :desc).limit(1).last
  end

  private

  def archive_closed_data
    ArchiveWorker.perform_async(id)
  end

  def compute_totals
    self.period_total = net_total(invoices)
    self.perpetual_total = net_total(Invoice.where('created_at < ?', document_range.end))
    self.footprint = compute_footprint
  end

  def boundary(date, adjacency)
    earlier = AccountingPeriod.where(adjacency)
    earlier = earlier.where('closed_at < ?', closed_at) if closed_at
    zones = earlier.limit(1).pluck(:boundary_time_zone)
    zone = zones.empty? ? boundary_time_zone : zones.first
    date.in_time_zone(Time.find_zone!(zone || 'UTC')).utc
  end

  def net_total(scope)
    scope.where(type: [nil, 'Avoir']).includes(:invoice_items).sum do |invoice|
      amount = invoice.invoice_items.sum(&:net_amount)
      invoice.is_a?(Avoir) ? -amount : amount
    end
  end

  def compute_footprint
    columns = AccountingPeriod.columns.map(&:name)
                              .delete_if { |c| %w[id footprint created_at updated_at].include? c }

    values = columns.map do |column|
      column == 'closed_at' && boundary_time_zone ? closed_at.in_time_zone(boundary_time_zone) : self[column]
    end
    Integrity::Checksum.text("#{values.join}#{previous_period&.footprint}")
  end
end
