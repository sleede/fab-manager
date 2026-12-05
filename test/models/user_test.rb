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
