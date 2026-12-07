# frozen_string_literal: true

# Activity filters on the sign-in history tracked by Devise.
# current_sign_in_at holds the most recent successful sign-in; last_sign_in_at holds the one before it.
module UserActivityConcern
  extend ActiveSupport::Concern

  included do
    scope :inactive_for_3_years, lambda {
      cutoff = 3.years.ago
      # Incomplete tracking data (a previous sign-in or a positive counter) cannot establish inactivity.
      never_signed_in = where(current_sign_in_at: nil, last_sign_in_at: nil, sign_in_count: 0)
                        .where('users.created_at < ?', cutoff)
      where('users.current_sign_in_at < ?', cutoff).or(never_signed_in)
    }
  end
end
