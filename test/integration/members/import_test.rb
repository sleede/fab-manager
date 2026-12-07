# frozen_string_literal: true

require 'test_helper'
require 'csv'

class ImportTest < ActionDispatch::IntegrationTest
  # Called before every test method runs. Can be used
  # to set up fixture information.
  def setup
    @admin = User.find_by(username: 'admin')
    login_as(@admin, scope: :user)
  end

  test 'bulk import members through CSV' do
    bulk_csv = fixture_file_upload('members.csv', 'text/csv')
    post '/api/imports/members',
         params: {
           import_members: bulk_csv,
           update_field: 'id'
         }, headers: default_headers

    assert_equal 201, response.status, response.body
    assert_match Mime[:json].to_s, response.content_type

    # Check that the returned import was created
    import = json_response(response.body)
    assert_not_nil import[:id], 'no returned id for the import'
    db_import = Import.find(import[:id])
    assert_not_nil db_import

    # run the import synchronously
    worker = MembersImportWorker.new
    worker.perform(import[:id])

    # check the results were written
    db_import.reload
    assert_not_empty db_import.results, 'import results were not written'
    res = db_import.results_hash
    assert_not_nil res[0][:row], 'import result does not contains the imported data row'
    assert_not_nil res[1][:status], 'import result does not contains the operation applied to the row (create/update)'
    assert_not_nil res[1][:result], 'import result does not contains the result of the operation'

    # check the results match the expectations
    assert_not_nil res[1][:user], 'wrong user: victor hugo is expected to have been created in database'
    assert_equal 'create', res[1][:status], 'wrong operation: victor hugo should have been created'
    assert res[1][:result], 'wrong result: operation should have succeeded'
    assert_equal 1, User.where(id: res[1][:user]).count, 'victor hugo was not found in database'
    assert_equal({ number: 2 }, res[0][:row])
    assert User.find(res[1][:user]).password_invitation_pending?
    assert_equal 'VH1802', User.find(res[1][:user]).invoicing_profile.external_id, 'victor hugo has a wrong external ID'

    assert_not_nil res[3][:user], 'wrong user: louise michel is expected to have been created in database'
    assert_equal 'create', res[3][:status], 'wrong operation: louise michel should have been created'
    assert res[3][:result], 'wrong result: operation should have succeeded'
    assert_equal 1, User.where(id: res[3][:user]).count, 'louise michel was not found in database'

    assert_not_nil res[5][:user], 'wrong user: ambroise croizat is expected to have been created in database'
    assert_equal 'create', res[5][:status], 'wrong operation: ambroise croizat should have been created'
    assert res[5][:result], 'wrong result: operation should have succeeded'
    assert_equal 1, User.where(id: res[5][:user]).count, 'ambroise croizat was not found in database'

    assert_nil res[7][:user], 'wrong user: rirette maitrejean is not expected to have been created in database'
    assert_equal 'create', res[7][:status], 'wrong operation: rirette maitrejean should have been created'
    assert_not res[7][:result], 'wrong result: operation should have failed'
    input_rows = CSV.read(file_fixture('members.csv'), headers: true, col_sep: ';')
    assert_equal 0, Profile.where(last_name: input_rows[3]['last_name']).count, 'rirette maitrejean was found in database'

    assert_equal 'blank', res[8][:email]
    assert_equal 'blank', res[8][:username]

    assert_not_nil res[10][:user], 'wrong user: jean dupont is expected to exists in database'
    assert_equal 'update', res[10][:status], 'wrong operation: jean dupont should have been updated'
    assert res[10][:result], 'wrong result: operation should have succeeded'
    updated = User.find(res[10][:user])
    assert_equal input_rows[4]['email'], updated.unconfirmed_email
    assert_not_equal updated.unconfirmed_email, updated.email
  end

  test 'a row refused by a database constraint fails alone and the report keeps validation codes' do
    member = users(:user2)
    group = Group.first.slug
    csv = CSV.generate(col_sep: ';') do |out|
      out << %w[id username email first_name last_name group]
      out << [member.id, 'fm17-taken-id', 'fm17-taken-id@example.test', 'Test', 'Constraint', group]
      out << [9_999_999_999, 'fm17-range', 'fm17-range@example.test', 'Test', 'Range', group]
      out << [nil, member.username, 'fm17-taken-username@example.test', 'Test', 'Validation', group]
      out << [nil, 'fm17-created', 'fm17-created@example.test', 'Test', 'Created', group]
    end
    Tempfile.create(['members', '.csv']) do |file|
      file.write(csv)
      file.rewind
      post '/api/imports/members', params: { import_members: Rack::Test::UploadedFile.new(file.path, 'text/csv'), update_field: 'email' },
                                   headers: default_headers
    end
    assert_response :created
    record = Import.find(json_response(response.body)[:id])
    MembersImportWorker.new.perform(record.id)
    created = User.find_by!(email: 'fm17-created@example.test')
    assert_equal [
      { row: { number: 2 } }, { status: 'create', result: false }, { error: 'invalid_row' },
      { row: { number: 3 } }, { status: 'create', result: false }, { error: 'invalid_row' },
      { row: { number: 4 } }, { status: 'create', result: false }, { username: 'taken' },
      { row: { number: 5 } }, { status: 'create', result: true, user: created.id }
    ], record.reload.results_hash
    assert_not User.exists?(email: 'fm17-taken-id@example.test')
    assert_nil record[:attachment]
  end
end
