# frozen_string_literal: true

namespace :fablab do
  namespace :imports do
    desc 'Inventory historical member imports older than DAYS (default 7). Use APPLY=1 to remove sources and minimize reports.'
    task cleanup_members: :environment do
      days = Integer(ENV.fetch('DAYS', '7'), 10)
      abort 'DAYS must be positive' unless days.positive?

      counts = Members::ImportCleanup.legacy(before: days.days.ago, apply: ENV['APPLY'] == '1')
      puts counts.map { |key, value| "#{key}=#{value}" }.join(' ')
      abort 'Some member imports require review' if counts[:failed].positive?
    end
  end
end
