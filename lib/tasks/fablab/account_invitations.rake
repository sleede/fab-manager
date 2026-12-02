# frozen_string_literal: true

namespace :fablab do
  namespace :auth do
    desc 'Count legacy account emails in Sidekiq. With producers and workers stopped, APPLY=1 replaces their credential arguments.'
    task sanitize_invitation_jobs: :environment do
      require 'legacy_account_invitation_jobs'

      count = Sidekiq.redis { |redis| LegacyAccountInvitationJobs.new(redis, apply: ENV['APPLY'] == '1').run }
      puts "Matching legacy account emails: #{count}"
    end
  end
end
