# frozen_string_literal: true

# Provides helper methods to bulk-import some users from a CSV file
class Members::ImportService
  # Deterministic data errors raised inside a row savepoint fail that row only; other errors retry the whole import.
  ROW_ERRORS = [ActiveRecord::RecordNotFound, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, ActiveRecord::InvalidForeignKey,
                ActiveRecord::NotNullViolation, ActiveRecord::ValueTooLong, ActiveRecord::RangeError, ActiveModel::RangeError,
                ArgumentError].freeze

  class << self
    def import(import)
      path = import.member_source_path
      return [{ error: 'source_missing' }] unless path

      # A malformed legacy file must roll back any rows parsed before the syntax error.
      User.transaction(requires_new: true) do
        report = []
        number = 1
        File.open(path, 'rb') do |file|
          Members::ImportCsv.rows(file, import.update_field) do |row|
            report << { row: { number: number += 1 } }
            report.concat(process_row(import, row))
          end
        end
        report
      end
    rescue Errno::ENOENT, Members::ImportCsv::Invalid
      [{ error: 'invalid_source' }]
    end

    private

    def process_row(import, row)
      user = User.find_by(import.update_field => row[import.update_field]) if row[import.update_field].present?
      operation = user ? 'update' : 'create'
      outcome = { status: operation, result: false }
      details = nil
      User.transaction(requires_new: true) do
        params = row_to_params(row, user)
        unless user
          params[:profile_attributes] ||= {}
          user = User.new(params)
          user.build_invoicing_profile unless user.invoicing_profile
          user.build_statistic_profile unless user.statistic_profile
        end
        service = Members::MembersService.new(user)
        saved = operation == 'update' ? service.update(params, import.user) : service.create(import.user, params)
        if saved
          outcome.merge!(result: true, user: user.id)
        else
          details = validation_codes(user.errors)
          raise ActiveRecord::Rollback
        end
      end
      [outcome, details].compact
    rescue *ROW_ERRORS
      [outcome, { error: 'invalid_row' }].compact
    end

    # Attribute names and validator codes come from the application, never from submitted values or interpolated messages.
    def validation_codes(errors)
      codes = errors.details.transform_values do |details|
        details.map { |detail| detail[:error].is_a?(Symbol) ? detail[:error].to_s : 'invalid' }.uniq.join(',')
      end
      codes.presence || { error: 'invalid_row' }
    end

    def hashify(row, property, value: row[property], key: property.to_sym)
      res = {}
      res[key] = value if row[property]
      res
    end

    def row_to_params(row, user)
      res = {}

      res.merge! hashify(row, 'id')
      res.merge! hashify(row, 'username')
      res.merge! hashify(row, 'email')
      res.merge! hashify(row, 'allow_contact', value: row['allow_contact'] == 'yes', key: :is_allow_contact)
      res.merge! hashify(row, 'allow_newsletter', value: row['allow_newsletter'] == 'yes', key: :is_allow_newsletter)
      res.merge! hashify(row, 'group', value: group_id(row), key: :group_id)
      res.merge! hashify(row, 'tags', value: tag_ids(row), key: :tag_ids)

      profile_attributes = profile(row, user)
      res[:profile_attributes] = profile_attributes if profile_attributes

      invoicing_profile_attributes = invoicing_profile(row, user)
      res[:invoicing_profile_attributes] = invoicing_profile_attributes if invoicing_profile_attributes

      statistic_profile_attributes = statistic_profile(row, user)
      res[:statistic_profile_attributes] = statistic_profile_attributes if statistic_profile_attributes

      res
    end

    def group_id(row)
      return unless row['group']

      Group.friendly.find(row['group'])&.id
    end

    def tag_ids(row)
      return unless row['tags']

      Tag.where(id: row['tags'].split(',')).map(&:id)
    end

    def profile(row, user)
      res = {}

      res.merge! hashify(row, 'first_name')
      res.merge! hashify(row, 'last_name')
      res.merge! hashify(row, 'phone')
      res.merge! hashify(row, 'interests', key: :interest)
      res.merge! hashify(row, 'softwares', key: :software_mastered)
      res.merge! hashify(row, 'website')
      res.merge! hashify(row, 'job')
      res.merge! social_networks(row)

      res[:id] = user.profile.id if user&.profile

      res
    end

    def social_networks(row)
      res = {}
      networks = %w[facebook twitter viadeo linkedin instagram youtube vimeo dailymotion github echosciences pinterest lastfm flickr]
      networks.each do |network|
        res.merge! hashify(row, network)
      end
      res
    end

    def invoicing_profile(row, user)
      res = {}

      res.merge! hashify(row, 'external_id')

      res[:id] = user.invoicing_profile.id if user&.invoicing_profile

      address_attributes = address(row, user)
      res[:address_attributes] = address_attributes if address_attributes

      organization_attributes = organization(row, user)
      res[:organization_attributes] = organization_attributes if organization_attributes

      res
    end

    def statistic_profile(row, user)
      res = {}

      res.merge! hashify(row, 'gender', value: row['gender'] == 'male')
      res.merge! hashify(row, 'birthdate', key: :birthday)

      res[:id] = user.statistic_profile.id if user&.statistic_profile

      training_ids = training_ids(row)
      res[:training_ids] = training_ids if training_ids

      res
    end

    def address(row, user)
      return unless row['address']

      res = { address: row['address'] }

      res[:id] = user.invoicing_profile.address.id if user&.invoicing_profile&.address

      res
    end

    def organization(row, user)
      return unless row['organization_name']

      res = { name: row['organization_name'] }

      res[:id] = user.invoicing_profile.organization.id if user&.invoicing_profile&.organization

      address_attributes = organization_address(row, user)
      res[:address_attributes] = address_attributes if address_attributes

      res
    end

    def organization_address(row, user)
      return unless row['organization_address']

      res = { address: row['organization_address'] }

      res[:id] = user.invoicing_profile.organization.address.id if user&.invoicing_profile&.organization&.address

      res
    end

    def training_ids(row)
      return unless row['trainings']

      Training.where(id: row['trainings'].split(',')).map(&:id)
    end
  end
end
