# frozen_string_literal: true

require 'securerandom'

# Ensure the passwords are secure enough
class SecurePassword
  LOWER_LETTERS = ('a'..'z').to_a
  UPPER_LETTERS = ('A'..'Z').to_a
  DIGITS = ('0'..'9').to_a
  SPECIAL_CHARS = ['!', '#', '$', '%', '&', '(', ')', '*', '+', ',', '-', '.', '/', ':', ';', '<', '=', '>', '?', '@', '[', ']', '^', '_', '{',
                   '|', '}', '~', "'", '`', '"'].freeze

  def self.generate
    character_sets = [LOWER_LETTERS, UPPER_LETTERS, DIGITS, SPECIAL_CHARS]
    character_sets.flat_map { |characters| characters.sample(4, random: SecureRandom) }.shuffle(random: SecureRandom).join
  end

  def self.secured?(password)
    password_as_array = password.chars
    password_as_array.any? { |c| c.in? LOWER_LETTERS } &&
      password_as_array.any? { |c| c.in? UPPER_LETTERS } &&
      password_as_array.any? { |c| c.in? DIGITS } &&
      password_as_array.any? { |c| c.in? SPECIAL_CHARS }
  end
end
