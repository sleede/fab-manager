# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'
require 'tmpdir'

class AccountingPeriodBoundariesTest < ActiveSupport::TestCase
  [
    ['America/Montreal', '2011-06-30', '2011-06-30 04:00Z', '2011-07-01 04:00Z'],
    ['America/Montreal', '2011-01-31', '2011-01-31 05:00Z', '2011-02-01 05:00Z'],
    ['America/Montreal', '2011-03-13', '2011-03-13 05:00Z', '2011-03-14 04:00Z'],
    ['America/Montreal', '2011-11-06', '2011-11-06 04:00Z', '2011-11-07 05:00Z'],
    ['UTC', '2011-06-30', '2011-06-30 00:00Z', '2011-07-01 00:00Z'],
    ['Asia/Tokyo', '2011-06-30', '2011-06-29 15:00Z', '2011-06-30 15:00Z']
  ].each do |zone, day, start_utc, next_utc|
    test "documents belong to exactly one local day on #{day} in #{zone}" do
      Time.use_zone(zone) do
        date = Date.iso8601(day)
        first = Time.zone.parse(start_utc)
        following = Time.zone.parse(next_utc)
        times = [first - 1.second, first, following - 30.minutes, following - Rational(1, 1_000_000), following]
        invoices = times.map { |instant| issue(Invoice, instant) }
        schedules = times.map { |instant| issue(PaymentSchedule, instant) }

        [[date.prev_day, [0]], [date, [1, 2, 3]], [date.next_day, [4]]].each do |period_day, indices|
          period = AccountingPeriod.new(start_at: period_day, end_at: period_day)
          assert_equal invoices.values_at(*indices).map(&:id), period.invoices.order(:id).ids
          assert_equal schedules.values_at(*indices).map(&:id), period.payment_schedules.order(:id).ids
        end
      end
    end
  end

  test 'closing and archiving use the same documents and net totals across local midnight' do
    Time.use_zone('America/Montreal') do
      issue(Invoice, Time.utc(2011, 6, 1, 3, 59), 700)
      first = issue(Invoice, Time.utc(2011, 6, 1, 4), 1100)
      late = issue(Invoice, Time.utc(2011, 7, 1, 3, 30), 500)
      credit = issue(Avoir, Time.utc(2011, 7, 1, 3, 59), 200)
      schedule = issue(PaymentSchedule, Time.utc(2011, 7, 1, 3, 30))
      midnight = Time.utc(2011, 7, 1, 4)
      july_invoice = issue(Invoice, midnight, 3100)
      july_schedule = issue(PaymentSchedule, midnight)
      period = close_period('2011-06-01', '2011-06-30', closed_at: Time.utc(2011, 7, 1, 5))
      july = close_period('2011-07-01', '2011-07-01', closed_at: Time.utc(2011, 7, 2, 5))

      assert_equal [1400, 2100], [period.period_total, period.perpetual_total]
      assert_equal [3100, 5200], [july.period_total, july.perpetual_total]
      assert_equal [july_invoice.id], july.invoices.ids
      assert_equal [july_schedule.id], july.payment_schedules.ids
      assert_predicate period, :check_footprint

      # Sidekiq can receive the July job before the June archive has been published.
      assert_raises(Errno::ENOENT) { ArchiveWorker.new.perform(july.id) }
      assert_not File.exist?(july.archive_file)

      Time.use_zone('UTC') do
        ArchiveWorker.new.perform(period.id)
        archive = Zip::File.open(period.archive_file) { |zip| JSON.parse(zip.read(period.archive_json_file)) }
        assert_equal [first.id, late.id, credit.id], archive.fetch('invoices').pluck('id')
        assert_equal [schedule.id], archive.fetch('payment_schedules').pluck('id')
        assert_equal({ 'period_total' => '$14.00', 'perpetual_total' => '$21.00' }, archive.fetch('totals'))
        assert_equal period.footprint, archive.fetch('period_footprint')
        assert_predicate period.reload, :check_footprint

        ArchiveWorker.new.perform(july.id)
        next_archive = Zip::File.open(july.archive_file) { |zip| JSON.parse(zip.read(july.archive_json_file)) }
        assert_equal Integrity::Checksum.file(period.archive_file), next_archive.fetch('previous_archive').fetch('checksum')
        assert_equal [july_invoice.id], next_archive.fetch('invoices').pluck('id')
        assert_equal [july_schedule.id], next_archive.fetch('payment_schedules').pluck('id')
      end
    ensure
      FileUtils.rm_f(period.archive_file) if period
      FileUtils.rm_f(july.archive_file) if july
    end
  end

  test 'the closing integrity check includes the last evening' do
    Time.use_zone('America/Montreal') do
      invoice = issue(Invoice, Time.utc(2011, 7, 1, 3, 30), 1200)
      invoice.update!(total: 1300)
      period = AccountingPeriod.new(start_at: '2011-06-01', end_at: '2011-06-30', closed_at: Time.current, user: users(:user1))

      assert_not period.valid?
      assert_includes period.errors.attribute_names, :"invoice_#{invoice.reference}"
    end
  end

  test 'new documents cannot be dated inside the closed day' do
    Time.use_zone('America/Montreal') do
      issued = issue(Invoice, Time.utc(2011, 3, 13, 12), 500)
      close_period('2011-03-13', '2011-03-13')
      # Only the issue date of a new document is checked: saving an archived invoice behaves as before.
      assert_predicate issued.reload, :valid?
      [[Time.utc(2011, 3, 13, 4, 59, 59), false], [Time.utc(2011, 3, 13, 5), true],
       [Time.utc(2011, 3, 14, 3, 59, 59), true], [Time.utc(2011, 3, 14, 4), false]].each do |instant, closed|
        [Invoice.new(created_at: instant), PaymentSchedule.new(created_at: instant),
         Avoir.new(avoir_date: instant, created_at: instant), Avoir.new(avoir_date: instant)].each do |document|
          document.valid?
          assert_equal closed, document.errors[:date].present?, "#{document.class} at #{instant}"
        end
      end

      travel_to(Time.utc(2011, 3, 14, 3, 30)) do
        invoice = Invoice.new
        invoice.valid?
        assert_predicate invoice.errors[:date], :present?
      end
    end
  end

  test 'a retry preserves the published legacy archive byte for byte and its recorded totals and footprint' do
    period = accounting_periods(:period2015)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'legacy.zip')
      FileUtils.cp(period.archive_file, path)
      digest = Digest::SHA256.file(path).hexdigest
      archived = Zip::File.open(path) { |zip| JSON.parse(zip.read(period.archive_json_file)) }

      period.stub(:archive_file, path) do
        AccountingPeriod.stub(:find, period) { ArchiveWorker.new.perform(period.id) }
      end
      assert_equal digest, Digest::SHA256.file(path).hexdigest
      assert_equal [1500, 4500, archived.fetch('period_footprint')], [period.reload.period_total, period.perpetual_total, period.footprint]
      assert_predicate period, :check_footprint
    end
  end

  test 'a legacy closure keeps the UTC selection recorded under the old rule' do
    period = accounting_periods(:period2015)
    Time.use_zone('America/Montreal') do
      invoice = Invoice.first
      schedule = PaymentSchedule.first
      [invoice, schedule].each { |document| set_legacy_date(document, Time.utc(2016, 1, 1, 3, 30)) }
      assert_not period.invoices.exists?(invoice.id)
      assert_not period.payment_schedules.exists?(schedule.id)
      [invoice, schedule].each { |document| set_legacy_date(document, Time.utc(2015, 1, 1)) }
      assert period.invoices.exists?(invoice.id)
      assert period.payment_schedules.exists?(schedule.id)
    end
  end

  test 'after a legacy UTC closure, a zone ahead of UTC does not archive the legacy day again' do
    legacy = accounting_periods(:period2015)
    Time.use_zone('Asia/Tokyo') do
      schedule = PaymentSchedule.first
      # January 1 in Tokyo, but already archived with 2015 under the UTC rule.
      set_legacy_date(schedule, Time.utc(2015, 12, 31, 21))
      period = AccountingPeriod.new(start_at: '2016-01-01', end_at: '2016-01-01', closed_at: Time.current, user: users(:user1))

      assert_predicate period, :valid?
      assert_equal legacy.document_range.end, period.document_range.begin
      assert legacy.payment_schedules.exists?(schedule.id)
      assert_not period.payment_schedules.exists?(schedule.id)
    end
  end

  test 'after a legacy UTC closure, a zone behind UTC archives the evening left out by the UTC rule' do
    legacy = accounting_periods(:period2015)
    Time.use_zone('America/Montreal') do
      schedule = PaymentSchedule.first
      # December 31 in Montreal, but after the UTC end of the legacy archive.
      set_legacy_date(schedule, Time.utc(2016, 1, 1, 3, 30))
      invoice = issue(Invoice, Time.utc(2016, 1, 1, 3, 45), 900)
      period = close_period('2016-01-01', '2016-01-01')

      assert_equal legacy.document_range.end, period.document_range.begin
      assert_not legacy.payment_schedules.exists?(schedule.id)
      assert period.payment_schedules.exists?(schedule.id)
      assert_includes period.invoices.ids, invoice.id
      before = period.send(:net_total, Invoice.where('created_at < ?', legacy.document_range.end))
      assert_equal before + period.period_total, period.perpetual_total
    end
  end

  test 'a closure made later never moves the boundary of an earlier closure' do
    legacy = accounting_periods(:period2015)
    recorded = legacy.document_range
    Time.use_zone('Asia/Tokyo') do
      period = close_period('2014-12-31', '2014-12-31')

      assert_equal recorded, legacy.reload.document_range
      assert_equal Time.zone.local(2014, 12, 31)...recorded.begin, period.document_range
    end
  end

  test 'a period may close at the first instant after its last local day' do
    Time.use_zone('America/Montreal') do
      period = AccountingPeriod.new(start_at: '2011-11-06', end_at: '2011-11-06', user: users(:user1))
      [Time.utc(2011, 11, 7, 4, 59, 59), Time.utc(2011, 11, 7, 5)].each do |instant|
        travel_to(instant) do
          period.closed_at = Time.current
          assert_equal instant.hour == 5, period.valid?
        end
      end
    end
  end

  private

  def set_legacy_date(document, instant)
    # These fixtures represent records issued before the period was closed.
    document.update_column(:created_at, instant) # rubocop:disable Rails/SkipsModelValidations
  end

  def close_period(first, last, closed_at: Time.current)
    AccountingPeriod.create!(start_at: first, end_at: last, closed_at: closed_at, user: users(:user1))
  end

  def issue(klass, instant, amount = 0)
    user = users(:user1)
    document = klass.new(created_at: instant, total: amount, payment_method: 'cash',
                         invoicing_profile: user.invoicing_profile, operator_profile: user.invoicing_profile,
                         statistic_profile: user.statistic_profile)
    document.avoir_date = instant if document.is_a?(Avoir)
    document.invoice_items.build(amount: amount, description: 'Test item', object_type: 'Error', object_id: 1, main: true) if amount.positive?
    document.save!
    document
  end
end
