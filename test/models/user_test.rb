# frozen_string_literal: true

# Copyright 2015-2017, the Linux Foundation, IDA, and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'
require 'minitest/mock'

# rubocop:disable-next Metrics/ClassLength
class UserTest < ActiveSupport::TestCase
  setup do
    @user = User.new(
      name: 'Example User', email: 'user@example.com',
      provider: 'local',
      password: 'p@$$w0rd', password_confirmation: 'p@$$w0rd'
    )
  end

  test 'should be valid' do
    assert @user.valid?
  end

  test 'name should be present' do
    @user.name = ''
    assert_not @user.valid?
  end

  test 'email should be present' do
    @user.email = ' '
    assert_not @user.valid?
  end

  test 'username should not be too long' do
    @user.name = 'a' * 51
    assert_not @user.valid?
  end

  test 'email should not be too long' do
    @user.email = ('e' * 250) + '@mail.com'
    assert_not @user.valid?
  end

  test 'email validation should accept good emails' do
    good_emails = %w[
      user@mail.com USER@foo.COM A_US-ER@abc.mail.org
      first.last@foo.co hello+bye@baz.uk
    ]
    good_emails.each do |good_email|
      @user.email = good_email
      assert @user.valid?, "#{good_email.inspect} should be valid"
    end
  end

  test 'email validation should reject bad emails' do
    bad_emails = %w[
      user@mail,com user_at_foo.org user.name@mail.
      foo@bar_baz.com foo@bar+baz.com
    ]
    bad_emails.each do |bad_email|
      @user.email = bad_email
      assert_not @user.valid?, "#{bad_email.inspect} should be invalid"
    end
  end

  test 'emails should be unique' do
    duplicate_user = @user.dup
    @user.save!
    assert_not duplicate_user.valid?
  end

  test 'emails should be unique when ignoring case' do
    duplicate_user = @user.dup
    duplicate_user.email = @user.email.upcase
    @user.save!
    assert_not duplicate_user.valid?
  end

  # test 'password should be present and not empty' do
  #   @user.password = @user.password_confirmation = ' ' * 7
  #   assert_not @user.valid?
  # end

  test 'password should have a minimum length' do
    @user.password = @user.password_confirmation = 'a' * 7
    assert_not @user.valid?
  end

  test 'rekey test' do
    # This is a setup to create a user encrypted with both an "old" key and "old" salt.
    user1 = User.new(provider: 'local')
    old_key = ['ea' * 32].pack('H*')
    old_salt = ['fb' * 32].pack('H*')
    email_address = 'bogus@stuff.com'
    old_provider = user1.send(:build_key_provider, old_key, old_salt)
    old_ciphertext = ActiveRecord::Encryption.encryptor.encrypt(
      email_address, key_provider: old_provider
    )
    user1.write_attribute(:original_email, old_ciphertext)
    user1.write_attribute(:email, old_ciphertext)
    user1.write_attribute(:encrypted_email, 'old ciphertext')
    user1.write_attribute(:encrypted_email_iv, 'old iv')
    user1.write_attribute(:email_bidx, 'old blind index')
    # Setup done, now invoke rekey with both old_key and old_salt.
    user1.rekey(old_key, old_salt)
    # Check if rekey results are correct under the current key and salt
    assert_equal email_address, user1.email
    assert_nil user1.encrypted_email
    assert_nil user1.encrypted_email_iv
    assert_nil user1.email_bidx
    assert_equal(
      email_address,
      ActiveRecord::Encryption.encryptor.decrypt(
        user1.ciphertext_for(:original_email)
      )
    )
  end

  test 'the blind index key alone cannot decrypt email addresses' do
    user = users(:test_user)
    blind_index_key = [User::TEST_EMAIL_BLIND_INDEX_KEY].pack('H*')
    provider = user.send(
      :build_key_provider, blind_index_key,
      ActiveRecord::Encryption.config.key_derivation_salt
    )
    assert_raises(ActiveRecord::Encryption::Errors::Decryption) do
      ActiveRecord::Encryption.encryptor.decrypt(
        user.ciphertext_for(:email), key_provider: provider
      )
    end
  end

  test 'rekey_all rekeys users encrypted under the old keys' do
    old_key = ['ea' * 32].pack('H*')
    old_salt = ['fb' * 32].pack('H*')
    user = users(:test_user)
    old_provider = user.send(:build_key_provider, old_key, old_salt)
    old_ciphertext = ActiveRecord::Encryption.encryptor.encrypt(
      'rekeyed@example.org', key_provider: old_provider
    )
    store_raw_email_ciphertext(user, old_ciphertext)

    assert_equal [], User.rekey_all(old_key, old_salt)
    assert_equal 'rekeyed@example.org', user.reload.email
  end

  test 'rekey_all treats users already under the current keys as done' do
    old_key = ['ea' * 32].pack('H*')
    old_salt = ['fb' * 32].pack('H*')
    email = users(:test_user).email

    assert_equal [], User.rekey_all(old_key, old_salt)
    assert_equal email, users(:test_user).reload.email
  end

  test 'rekey_all reports users it cannot decrypt' do
    old_key = ['ea' * 32].pack('H*')
    old_salt = ['fb' * 32].pack('H*')
    user = users(:test_user)
    other_provider = user.send(:build_key_provider, ['cd' * 32].pack('H*'), old_salt)
    unreadable = ActiveRecord::Encryption.encryptor.encrypt(
      'lost@example.org', key_provider: other_provider
    )
    store_raw_email_ciphertext(user, unreadable)

    assert_equal [user.id], User.rekey_all(old_key, old_salt)
  end

  test 'rekey returns false and changes nothing for rows with no new-format address' do
    user = users(:test_user)
    old_key = ['ea' * 32].pack('H*')
    old_salt = ['fb' * 32].pack('H*')
    # Simulate a row the migration has not copied yet: legacy columns only.
    user.write_attribute(:email, nil)
    user.write_attribute(:original_email, nil)

    assert_not user.rekey(old_key, old_salt)
    assert_nil user.email
  end

  test 'associated projects should be destroyed' do
    @user.save!
    @user.projects.create!(
      homepage_url: 'https://www.example.org',
      repo_url: 'https://www.example.org/code'
    )
    assert_difference 'Project.count', -1 do
      @user.destroy
    end
  end

  test 'authenticated? should return false for a user with nil digest' do
    assert_not @user.authenticated?(:remember, '')
  end

  test 'gravatar URL for local user' do
    avatar_id = Digest::MD5.hexdigest(users(:admin_user).email.downcase)
    assert_equal "https://secure.gravatar.com/avatar/#{avatar_id}?d=mm&size=80",
                 users(:admin_user).avatar_url
  end

  test 'gravatar URL for github user' do
    assert_equal 'https://avatars.githubusercontent.com/github-user?size=80',
                 users(:github_user).avatar_url
  end

  test 'lookup_gravatar_url returns bogus hash when decryption unavailable' do
    bogus_url = "https://secure.gravatar.com/avatar/#{'0' * 32}"
    assert_equal bogus_url,
                 users(:admin_user).lookup_gravatar_url(decryption_available: false)
  end

  test 'gravatar_exists? is nil if we cannot tell' do
    user = users(:test_user)
    url = "#{user.lookup_gravatar_url}?d=404"
    { 200 => true, 404 => false, 429 => nil, 500 => nil }.each do |code, expected|
      stub_request(:head, url).to_return(status: code)
      actual = user.gravatar_exists?
      assert expected == actual, "#{code} gave #{actual.inspect}"
    end
    stub_request(:head, url).to_timeout
    assert_nil user.gravatar_exists?
    stub_request(:head, url).to_raise(Net::HTTPBadResponse)
    assert_nil user.gravatar_exists?
    stub_request(:head, url).to_return(status: 302, headers: { 'Location' => 'https://bad host/' })
    assert_nil user.gravatar_exists?
  end

  test 'fix_use_gravatar corrects only local users whose answer we know' do
    added, removed, unknown = User.where(provider: 'local').first(3)
    github = users(:github_user)
    stub_request(:head, /secure\.gravatar\.com/).to_return(status: 500)
    stub_request(:head, "#{added.lookup_gravatar_url}?d=404").to_return(status: 200)
    stub_request(:head, "#{removed.lookup_gravatar_url}?d=404").to_return(status: 404)
    added.update_columns(use_gravatar: false)
    [removed, unknown, github].each { |user| user.update_columns(use_gravatar: true) }
    User.fix_use_gravatar
    results = [added, removed, unknown, github].map { |user| user.reload.use_gravatar }
    assert_equal [true, false, true, true], results
  end

  test 'Bcrypt of text with full rounds' do
    ActiveModel::SecurePassword.min_cost = false
    assert_match(/\$2a\$/, User.digest('foobar'))
    ActiveModel::SecurePassword.min_cost = true
  end

  class StubUserEmail < User
    def email
      raise ActiveRecord::Encryption::Errors::Decryption
    end
  end

  test 'Test user.email_if_decryptable when not decryptable' do
    u = StubUserEmail.new
    assert_equal 'CANNOT_DECRYPT', u.email_if_decryptable
    assert_equal "https://secure.gravatar.com/avatar/#{'0' * 32}",
                 u.lookup_gravatar_url(decryption_available: true)
  end

  # deliverable_email? is the one place we decide whether an address can
  # be mailed at all, so that a caller deciding whether to send cannot
  # disagree with the mailer doing the sending.  Each rejection below is
  # a reason a mailer already declined to send; see
  # docs/warning_failures.md.
  test 'deliverable_email? accepts a usable address' do
    assert_predicate users(:test_user), :deliverable_email?
  end

  test 'deliverable_email? rejects a missing address' do
    assert_not_predicate User.new, :deliverable_email?
  end

  test 'deliverable_email? rejects an address that will not decrypt' do
    assert_not_predicate StubUserEmail.new, :deliverable_email?
  end

  test 'deliverable_email? rejects an address without an at sign' do
    u = users(:test_user)
    u.email = 'no-at-sign'
    assert_not_predicate u, :deliverable_email?
  end

  test 'Data model encrypted email addresses work' do
    # We precompute the user data fixtures, and it's possible we got it wrong.
    # Walk through the data set to do sanity checks for each value.
    User.find_each do |user|
      # puts(user.name)
      assert user.name.present?, "Empty name for #{user.id}"
      assert user.ciphertext_for(:email).present?,
             "Encrypted email not present for #{user.name}"
      assert user.ciphertext_for(:original_email).present?,
             "Encrypted original_email not present for #{user.name}"
      # This will also fail if the email is not encrypted correctly:
      assert user.email.present?, "Email not present for #{user.name}"
      assert user.provider.present?, "Provider not present for #{user.name}"
      assert(
        user.provider != 'local' || user.password_digest.present?,
        "Local user has no password: #{user.name}, #{user.email}"
      )
      # Check that deterministic encryption query finds the user:
      assert_includes User.where(email: user.email), user
    end
  end

  test 'authenticate_local_user returns user with valid credentials' do
    user = users(:test_user)
    authenticated_user = User.authenticate_local_user(user.email, 'password')
    assert_equal user, authenticated_user
  end

  test 'authenticate_local_user returns nil with invalid password' do
    user = users(:test_user)
    authenticated_user = User.authenticate_local_user(user.email, 'wrong_password')
    assert_nil authenticated_user
  end

  test 'authenticate_local_user returns nil with non-existent email' do
    authenticated_user = User.authenticate_local_user('nonexistent@example.com', 'password')
    assert_nil authenticated_user
  end

  test 'verify_password_against_hash works correctly' do
    password = 'test_password'
    hash = User.digest(password)

    # Should return true for correct password
    assert User.verify_password_against_hash?(hash, password)

    # Should return false for incorrect password
    assert_not User.verify_password_against_hash?(hash, 'wrong_password')
  end

  # bcrypt raises an exception if given a null byte.
  test 'a password with a null byte is rejected without an exception' do
    user = users(:test_user)
    bad = "a-g00d!X\0password"
    assert_not user.update(password: bad, password_confirmation: bad)
    assert_includes user.errors[:password], I18n.t('error_messages.valid_text')
    user = User.find(user.id) # "reload" wouldn't clear the rejected password
    assert user.authenticate('password'), 'the old password must still work'

    [user.email, 'nonexistent@example.com'].each do |email|
      assert_nil User.authenticate_local_user(email, "password\0")
    end
    user.create_reset_digest
    assert_not user.authenticated?(:reset, "#{user.reset_token}\0")
  end

  # Otherwise a fast answer would reveal who signed up but hasn't activated.
  test 'authenticate_local_user does the same work if there is no password yet' do
    user = users(:test_user)
    user.update_column(:password_digest, nil) # rubocop:disable Rails/SkipsModelValidations
    checked = []
    # Claim a match, to show that we ignore the dummy check's result
    User.stub(:verify_password_against_hash?, ->(hash, _password) { checked << hash }) do
      assert_nil User.authenticate_local_user(user.email, 'password')
    end
    assert_equal [User::DUMMY_HASH], checked
  end

  test 'authenticate_local_user timing protection against email enumeration' do
    user = users(:test_user)

    # Warm up and reduce noise by running multiple iterations
    10.times do
      User.authenticate_local_user(user.email, 'wrong_password')
      User.authenticate_local_user('nonexistent@example.com', 'wrong_password')
    end

    # Collect 50 samples of each scenario for statistical analysis
    existing_email_times = []
    nonexistent_email_times = []

    50.times do
      # Time existing email with wrong password
      start_time = Time.current
      User.authenticate_local_user(user.email, 'wrong_password')
      existing_email_times << (Time.current - start_time)

      # Time non-existent email
      start_time = Time.current
      User.authenticate_local_user('nonexistent@example.com', 'wrong_password')
      nonexistent_email_times << (Time.current - start_time)
    end

    # Sort and remove outliers (best and worst 10 from each set)
    existing_trimmed = existing_email_times.sort[10..-11]
    nonexistent_trimmed = nonexistent_email_times.sort[10..-11]

    # Calculate averages of the trimmed data
    existing_avg = existing_trimmed.sum / existing_trimmed.size
    nonexistent_avg = nonexistent_trimmed.sum / nonexistent_trimmed.size

    # Compare the averages - they should be similar
    # Allow 50% variance for test environment noise, but should be much closer in practice
    timing_ratio = [existing_avg, nonexistent_avg].max / [existing_avg, nonexistent_avg].min
    assert timing_ratio < 1.5,
           "Timing difference too large (#{timing_ratio.round(3)}x) - " \
           'potential timing attack vulnerability. ' \
           "Existing avg: #{existing_avg.round(6)}s, " \
           "Nonexistent avg: #{nonexistent_avg.round(6)}s"
  end

  test 'find_unactivated_by_valid_token returns user with valid token' do
    user = users(:test_user_not_active)
    user.create_activation_digest
    user.save!
    assert_equal user, User.find_unactivated_by_valid_token(user.email, user.activation_token)
  end

  test 'find_unactivated_by_valid_token returns nil with invalid token' do
    user = users(:test_user_not_active)
    user.create_activation_digest
    user.save!
    assert_nil User.find_unactivated_by_valid_token(user.email, 'invalid_token')
  end

  test 'find_unactivated_by_valid_token returns nil for non-existent email' do
    assert_nil User.find_unactivated_by_valid_token('nobody@example.com', 'any_token')
  end

  test 'find_unactivated_by_valid_token returns nil for already-activated user' do
    user = users(:test_user)
    assert user.activated?
    user.create_activation_digest
    user.save!
    assert_nil User.find_unactivated_by_valid_token(user.email, user.activation_token)
  end

  test 'local users can create remember tokens' do
    user = users(:test_user) # Local user
    assert_equal 'local', user.provider
    assert_nil user.remember_digest

    user.remember
    assert_not_nil user.remember_digest
    assert_not_nil user.remember_token
  end

  test 'GitHub users cannot create remember tokens' do
    github_user = users(:github_user)
    assert_equal 'github', github_user.provider
    assert_nil github_user.remember_digest

    error =
      assert_raises(ArgumentError) do
        github_user.remember
      end
    assert_equal 'GitHub users cannot use remember tokens', error.message
    assert_nil github_user.reload.remember_digest
  end

  # hex_key_for (HexKeyManagement): production branch (env_test: false)
  # is never reached during normal test runs; exercise it explicitly here.

  test 'hex_key_for falls back to test key when EMAIL_ENCRYPTION_KEY absent' do
    saved = ENV.delete('EMAIL_ENCRYPTION_KEY')
    assert_equal User::TEST_EMAIL_ENCRYPTION_KEY,
                 User.send(:hex_key_for, env_var: 'EMAIL_ENCRYPTION_KEY',
                                          test_value: User::TEST_EMAIL_ENCRYPTION_KEY, env_test: false)
  ensure
    ENV['EMAIL_ENCRYPTION_KEY'] = saved if saved
  end

  test 'hex_key_for uses EMAIL_ENCRYPTION_KEY env var when set' do
    fake_key = 'a' * User::DIGITS_OF_EMAIL_ENCRYPTION_KEY
    saved = ENV.fetch('EMAIL_ENCRYPTION_KEY', nil)
    ENV['EMAIL_ENCRYPTION_KEY'] = fake_key
    assert_equal fake_key,
                 User.send(:hex_key_for, env_var: 'EMAIL_ENCRYPTION_KEY',
                                          test_value: User::TEST_EMAIL_ENCRYPTION_KEY, env_test: false)
  ensure
    ENV['EMAIL_ENCRYPTION_KEY'] = saved
  end

  test 'hex_key_for falls back to test key when EMAIL_BLIND_INDEX_KEY absent' do
    saved = ENV.delete('EMAIL_BLIND_INDEX_KEY')
    assert_equal User::TEST_EMAIL_BLIND_INDEX_KEY,
                 User.send(:hex_key_for, env_var: 'EMAIL_BLIND_INDEX_KEY',
                                          test_value: User::TEST_EMAIL_BLIND_INDEX_KEY, env_test: false)
  ensure
    ENV['EMAIL_BLIND_INDEX_KEY'] = saved if saved
  end

  test 'hex_key_for uses EMAIL_BLIND_INDEX_KEY env var when set' do
    fake_key = 'b' * User::DIGITS_OF_EMAIL_BLIND_INDEX_KEY
    saved = ENV.fetch('EMAIL_BLIND_INDEX_KEY', nil)
    ENV['EMAIL_BLIND_INDEX_KEY'] = fake_key
    assert_equal fake_key,
                 User.send(:hex_key_for, env_var: 'EMAIL_BLIND_INDEX_KEY',
                                          test_value: User::TEST_EMAIL_BLIND_INDEX_KEY, env_test: false)
  ensure
    ENV['EMAIL_BLIND_INDEX_KEY'] = saved
  end

  # --- purge_unactivated_accounts ---

  # Build an old never-activated local user and return it after saving.
  # Bypasses the auto-timestamp so created_at is in the purgeable past.
  def old_unactivated_user(email)
    u = User.new(
      name: 'Test Bot', email: email,
      password: 'p@$$w0rd', password_confirmation: 'p@$$w0rd',
      provider: 'local', activated: false, preferred_locale: 'en'
    )
    u.save!
    u.update_column(:created_at,
                    (User::UNACTIVATED_ACCOUNT_LIFETIME + 1.day).ago)
    u
  end

  test 'purge_unactivated_accounts deletes old unactivated local accounts' do
    u = old_unactivated_user('purge-old@example.com')
    User.purge_unactivated_accounts
    assert_not User.exists?(u.id)
  end

  test 'purge_unactivated_accounts keeps recently created unactivated accounts' do
    u = User.create!(
      name: 'New Bot', email: 'purge-new@example.com',
      password: 'p@$$w0rd', password_confirmation: 'p@$$w0rd',
      provider: 'local', activated: false, preferred_locale: 'en'
    )
    User.purge_unactivated_accounts
    assert User.exists?(u.id)
  end

  test 'purge_unactivated_accounts keeps activated local accounts' do
    User.purge_unactivated_accounts
    assert User.exists?(users(:test_user).id)
  end

  test 'purge_unactivated_accounts keeps old unactivated accounts that own a project' do
    u = old_unactivated_user('purge-with-project@example.com')
    project = u.projects.build(
      name: 'Purge Test Project',
      description: 'Temporary project for purge test',
      license: 'MIT',
      homepage_url: 'https://example.com',
      repo_url: 'https://example.com/repo',
      entry_locale: 'en'
    )
    project.save!(validate: false)
    User.purge_unactivated_accounts
    assert User.exists?(u.id)
  end

  test 'purge_unactivated_accounts keeps old unactivated accounts with additional rights' do
    u = old_unactivated_user('purge-with-rights@example.com')
    AdditionalRight.create!(user_id: u.id, project_id: projects(:one).id)
    User.purge_unactivated_accounts
    assert User.exists?(u.id)
  end

  test 'purge_unactivated_accounts does not touch github accounts' do
    u = users(:github_user)
    User.purge_unactivated_accounts
    assert User.exists?(u.id)
  end

  # Hardening: however the password changes (by a reset link or in the
  # account settings), an outstanding reset link stops working.
  test 'changing the password invalidates password reset links' do
    user = users(:test_user)
    user.create_reset_digest
    token = user.reset_token
    sent_at = user.reload.reset_sent_at
    user.update!(name: 'New name')
    assert user.authenticated?(:reset, token) # Other changes keep it
    user.update!(password: 'New1234!', password_confirmation: 'New1234!')
    assert_not user.reload.authenticated?(:reset, token)
    assert_equal sent_at, user.reset_sent_at # Still limits reset emails
  end

  private

  # update_columns would encrypt the ciphertext again under the current keys.
  def store_raw_email_ciphertext(user, ciphertext)
    User.where(id: user.id).update_all(
      ['original_email = ?, email = ?', ciphertext, ciphertext]
    )
  end

  def github_auth(uid, name)
    {
      provider: 'github', uid: uid,
      info: { name: name, email: "#{name}@example.org", nickname: name }
    }
  end

  test 'overlapping GitHub signups each get their own user' do
    second = nil
    # While the first signup sends its welcome email, a second signup
    # completes, as another thread could. Only the first call overlaps.
    overlap =
      lambda do |user|
        unless second
          second = :running
          second = User.create_with_omniauth(github_auth('9002', 'bob'))
        end
        ActionMailer::MessageDelivery.new(UserMailer, :github_welcome, user)
      end
    UserMailer.stub(:github_welcome, overlap) do
      first = User.create_with_omniauth(github_auth('9001', 'alice'))
      assert_equal '9001', first.uid
    end
    assert_equal '9002', second.uid
  end
end
