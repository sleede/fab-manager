# frozen_string_literal: true

# helpers for managing users with special roles
class UserService
  class << self
    def create_partner(params)
      generated_password = SecurePassword.generate
      group_id = Group.first.id
      user = User.new(
        email: params[:email],
        username: "#{params[:first_name]}#{params[:last_name]}".parameterize,
        password: generated_password,
        password_confirmation: generated_password,
        group_id: group_id
      )
      user.build_profile(
        first_name: params[:first_name],
        last_name: params[:last_name],
        phone: '0000000000'
      )
      user.build_statistic_profile(
        gender: true,
        birthday: Time.current
      )
      user.build_invoicing_profile(
        address: Address.new(address: 'Unknown Address')
      )
      user.validated_at = Time.current

      saved = user.save
      if saved
        user.remove_role :member
        user.add_role :partner
      end
      { saved: saved, user: user }
    end

    def create_admin(params)
      create_privileged_account(params, :admin)
    end

    def create_manager(params)
      create_privileged_account(params, :manager)
    end

    private

    def create_privileged_account(params, role)
      user = User.new(params.except(:password, :password_confirmation).merge(validated_at: Time.current))
      user.prepare_account_invitation
      user.send :set_slug

      saved = User.transaction do
        next false unless user.save

        user.add_role(role)
        user.remove_role(:member)
        true
      end
      { saved: saved, user: user }
    end
  end
end
