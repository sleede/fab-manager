# frozen_string_literal: true

require 'test_helper'

class UserTest < ActiveSupport::TestCase
  test 'must create wallet and profiles after create user' do
    u = User.create(username: 'user', email: 'userwallet@fabmanager.com', password: 'Testpassword1$', password_confirmation: 'Testpassword1$',
                    profile_attributes: { first_name: 'user', last_name: 'wallet', phone: '0123456789' },
                    statistic_profile_attributes: { gender: true, birthday: 18.years.ago })
    assert u.wallet.present?
    assert u.profile.present?
    assert u.invoicing_profile.present?
    assert u.statistic_profile.present?
  end

  test 'address completion and billing validity follow the requirement for missing, blank and filled addresses' do
    member = User.new(username: 'address-check', email: 'address-check@example.test', password: 'ValidPassword123!',
                      group: Group.first, profile: Profile.new(first_name: 'Postal', last_name: 'Fixture', phone: '0123456789'),
                      statistic_profile: StatisticProfile.new(gender: true, birthday: Date.new(1990, 1, 1)))
    admin = users(:user1)

    [false, true].each do |required|
      Setting.set('address_required', required, admin)
      member.invoicing_profile = nil
      assert_equal required, member.need_completion?, 'missing billing profile'
      member.build_invoicing_profile
      assert_equal required, member.need_completion?, 'missing address record'

      [nil, '', '   '].each do |address|
        member.invoicing_profile.build_address(address: address)
        assert_equal required, member.need_completion?, "address value: #{address.inspect}"
        assert_equal !required, member.invoicing_profile.valid?, "billing validity for #{address.inspect}"
      end

      member.invoicing_profile.address.address = '12 Test Street'
      assert_equal false, member.need_completion?
      assert member.invoicing_profile.valid?
      member.invoicing_profile.address.mark_for_destruction
      assert_equal !required, member.invoicing_profile.valid?, 'address marked for destruction'
    end
  end

  test 'confirming an address updates billing without rewriting an issued invoice' do
    member = users(:user2)
    invoice = member.invoices.first!
    path = invoice.file
    generated = !File.exist?(path)
    invoice.regenerate_invoice_pdf if generated
    digest = Digest::SHA256.file(path).hexdigest

    member.update!(email: 'fm20-billing@example.test')
    # A legacy billing profile may predate the current postal-address requirement.
    member.invoicing_profile.address&.destroy!
    Setting.set('address_required', true, users(:user1))
    assert_empty User.confirm_by_token(member.reload.confirmation_token).errors
    assert_equal 'fm20-billing@example.test', member.reload.email
    assert_equal member.email, member.invoicing_profile.email
    assert_equal digest, Digest::SHA256.file(path).hexdigest
  ensure
    FileUtils.rm_f(path) if generated
  end

  test 'destroying a user invalidates all member exports and deletes their physical files' do
    admin = User.create!(username: 'admin_user', email: 'admin_user@fabmanager.com', password: 'Testpassword1$', password_confirmation: 'Testpassword1$',
                         profile_attributes: { first_name: 'admin', last_name: 'user', phone: '0123456789' },
                         statistic_profile_attributes: { gender: true, birthday: 18.years.ago })

    member = User.create!(username: 'member_user', email: 'member_user@fabmanager.com', password: 'Testpassword1$', password_confirmation: 'Testpassword1$',
                          profile_attributes: { first_name: 'member', last_name: 'user', phone: '0123456789' },
                          statistic_profile_attributes: { gender: true, birthday: 18.years.ago })

    # Admin creates the export
    export = Export.create!(
      category: 'users',
      export_type: 'members',
      user: admin,
      extension: 'xlsx'
    )

    file_path = Rails.root.join(export.file)
    FileUtils.mkdir_p(File.dirname(file_path))
    File.write(file_path, 'dummy content')
    assert File.exist?(file_path)

    # When the member is destroyed, the admin's export must be destroyed and its file deleted,
    # together with every other cache that can identify a member (statistics fixtures included).
    assert_difference 'Export.count', -Export.personal_data.count do
      member.destroy
    end

    assert_not Export.exists?(export.id)
    assert_empty Export.personal_data
    refute File.exist?(file_path)
  end
end
