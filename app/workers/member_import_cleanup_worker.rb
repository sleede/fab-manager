# frozen_string_literal: true

# Recovers interrupted member imports and reclaims abandoned private uploads.
class MemberImportCleanupWorker
  include Sidekiq::Worker

  def perform
    Members::ImportCleanup.expired
  end
end
