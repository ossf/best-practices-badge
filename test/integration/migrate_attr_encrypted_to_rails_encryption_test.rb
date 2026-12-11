# frozen_string_literal: true

# Copyright the OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'
require Rails.root.join(
  'db',
  'migrate',
  '20261101170000_migrate_attr_encrypted_to_rails_encryption.rb'
)

# rubocop:disable-next Metrics/ClassLength
class MigrateAttrEncryptedToRailsEncryptionTest < ActiveSupport::TestCase
  test 'properly decrypts attr_encrypted email and re-encrypts with Rails encryption' do
    migration = MigrateAttrEncryptedToRailsEncryption.new
    key = [User::TEST_EMAIL_ENCRYPTION_KEY].pack('H*')
    user = users(:test_user_cs)

    decrypted = migration.decrypt_attr_encrypted_email(
      user.encrypted_email, user.encrypted_email_iv, key
    )
    assert_equal 'CaseSensitive@example.org', decrypted

    user.write_attribute(:email, nil)
    user.write_attribute(:original_email, nil)
    user.save!(touch: false, validate: false)
    assert_nil user.reload.email

    user.email = decrypted
    user.save!(touch: false, validate: false)
    user.reload

    assert_equal 'CaseSensitive@example.org', user.email
    assert_includes User.where(email: 'casesensitive@example.org'), user
    assert_includes User.where(email: 'CaseSensitive@example.org'), user
  end

  test 'migration can run repeatedly without changing ciphertext or timestamps' do
    with_migration_schema do |migration|
      migration.down
      legacy = migration.connection.select_rows(
        'SELECT id, encrypted_email, encrypted_email_iv, email_bidx, updated_at FROM users ORDER BY id'
      )
      migration.up
      first = migration.connection.select_rows('SELECT id, email, original_email FROM users ORDER BY id')
      migration.up
      assert_equal first, migration.connection.select_rows(
        'SELECT id, email, original_email FROM users ORDER BY id'
      )
      assert_equal legacy, migration.connection.select_rows(
        'SELECT id, encrypted_email, encrypted_email_iv, email_bidx, updated_at FROM users ORDER BY id'
      )
      assert_equal 'CaseSensitive@example.org', User.find(users(:test_user_cs).id).email
    end
  end

  test 'rollback preserves changed and newly created email addresses and their indexes' do
    with_migration_schema do |migration|
      changed = users(:test_user_cs)
      other_local = users(:test_user)
      swapped_email_a = other_local.email
      swapped_email_b = 'ChangedCase@example.org'
      other_local.update!(email: 'temp-swap@example.org')
      changed.update!(email: swapped_email_a)
      other_local.update!(email: swapped_email_b)
      added = User.create!(name: 'New User', email: 'NewCase@example.org', provider: 'github')
      expected = {
        changed.id => changed.email,
        other_local.id => other_local.email,
        added.id => added.email
      }
      migration.down
      migration.down
      expected.each do |id, email|
        row = migration.connection.select_one("SELECT * FROM users WHERE id = #{id}")
        assert_equal email, migration.decrypt_attr_encrypted_email(
          row['encrypted_email'], row['encrypted_email_iv'], [User::TEST_EMAIL_ENCRYPTION_KEY].pack('H*')
        )
        assert_equal BlindIndex.generate_bidx(email.downcase, key: User::TEST_EMAIL_BLIND_INDEX_KEY),
                     row['email_bidx']
      end
      migration.up
      User.reset_column_information
      expected.each do |id, email|
        assert_equal email, User.find(id).email
        assert_equal id, User.find_by(email: email.downcase).id
      end
    end
  end

  test 'copy_legacy_emails copies only rows lacking a new-format email' do
    with_migration_schema do |migration|
      user = users(:test_user_cs)
      User.where(id: user.id).update_all(email: nil, original_email: nil)
      assert_nil User.find(user.id).email

      assert_equal 1, migration.copy_legacy_emails
      assert_equal 'CaseSensitive@example.org', User.find(user.id).email
      assert_equal user.id, User.find_by(email: 'casesensitive@example.org').id
      assert_equal 0, migration.copy_legacy_emails
    end
  end

  test 'migration rejects corrupted legacy ciphertext instead of losing data' do
    migration = MigrateAttrEncryptedToRailsEncryption.new
    assert_raises(OpenSSL::Cipher::CipherError) do
      migration.decrypt_attr_encrypted_email(
        users(:test_user).encrypted_email, users(:test_user).encrypted_email_iv, ['f' * 64].pack('H*')
      )
    end
  end

  # key_hex (fail-closed): the production branch must never fall back to the
  # publicly known test keys. Normal test runs are Rails.env.test?, which
  # returns early, so drive the other branches by stubbing the env predicates.
  test 'key_hex raises in production when an email key env var is missing' do
    migration = MigrateAttrEncryptedToRailsEncryption.new
    saved = ENV.delete('EMAIL_ENCRYPTION_KEY')
    env = Rails.env
    env.stub(:test?, false) do
      env.stub(:production?, true) do
        error =
          assert_raises(StandardError) do
            migration.send(:key_hex, 'EMAIL_ENCRYPTION_KEY', '1')
          end
        assert_match(/EMAIL_ENCRYPTION_KEY must be set/, error.message)
      end
    end
  ensure
    ENV['EMAIL_ENCRYPTION_KEY'] = saved if saved
  end

  test 'key_hex uses the env var when set, even in production' do
    migration = MigrateAttrEncryptedToRailsEncryption.new
    fake_key = 'a' * User::DIGITS_OF_EMAIL_ENCRYPTION_KEY
    saved = ENV.fetch('EMAIL_ENCRYPTION_KEY', nil)
    ENV['EMAIL_ENCRYPTION_KEY'] = fake_key
    env = Rails.env
    env.stub(:test?, false) do
      env.stub(:production?, true) do
        assert_equal fake_key, migration.send(:key_hex, 'EMAIL_ENCRYPTION_KEY', '1')
      end
    end
  ensure
    ENV['EMAIL_ENCRYPTION_KEY'] = saved
  end

  test 'key_hex keeps the development fallback when a key env var is missing' do
    migration = MigrateAttrEncryptedToRailsEncryption.new
    saved = ENV.delete('EMAIL_ENCRYPTION_KEY')
    env = Rails.env
    env.stub(:test?, false) do
      env.stub(:production?, false) do
        assert_equal '1' * 64, migration.send(:key_hex, 'EMAIL_ENCRYPTION_KEY', '1')
      end
    end
  ensure
    ENV['EMAIL_ENCRYPTION_KEY'] = saved if saved
  end

  private

  def with_migration_schema
    migration = MigrateAttrEncryptedToRailsEncryption.new
    ActiveRecord::Base.transaction(requires_new: true) do
      migration.suppress_messages { yield migration }
      raise ActiveRecord::Rollback
    end
  ensure
    User.reset_column_information
    MigrateAttrEncryptedToRailsEncryption::MigrationUser.reset_column_information
  end
end
