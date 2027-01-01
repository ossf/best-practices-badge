# frozen_string_literal: true

# Copyright 2015-2017, the Linux Foundation, IDA, and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

# rubocop:disable-next Metrics/ClassLength
class User < ApplicationRecord
  extend HexKeyManagement

  # Use Rails' "has_secure_password" so that local accounts' password is
  # is *only* stored as a bcrypt digest in password_digest
  # (an iterated per-use salted hash).  We want users to be able to edit
  # their profiles later, so disable the default password validation
  # since it interferes with editing (see "validates :password" below).
  has_secure_password validations: false

  has_many :projects, dependent: :destroy
  attr_accessor :remember_token, :activation_token, :reset_token

  before_create :create_activation_digest

  # Hardening (least privilege): a password reset link stops working once
  # the password changes, however it changed (using that link, or in the
  # account settings).
  before_save { self.reset_digest = nil if will_save_change_to_password_digest? }

  has_many :additional_rights, dependent: :destroy
  has_many :login_sessions, dependent: :destroy

  # This is the minimum password length for *new* passwords. After increasing
  # this, users can log into existing user accounts even if they don't meet
  # this requirement.
  MIN_PASSWORD_LENGTH = 8

  # BCrypt hash function can handle maximum 72 characters, and if we pass
  # password of length more than 72 characters it ignores extra characters.
  # Hence there's a need to put a restriction on maximum password length.
  # This is an unfortunate limitation, but 72 characters is enough entropy
  # in practice.  See ActiveModel::SecurePassword.
  MAX_PASSWORD_LENGTH = 72

  # We use hexadecimal encoding (0010=\x00\x10), NOT Base64 or other
  DIGITS_OF_EMAIL_ENCRYPTION_KEY = 256 / 8 * 2 # 256-bit AES key in hex
  DIGITS_OF_EMAIL_BLIND_INDEX_KEY = 256 / 8 * 2 # 256-bit HMAC key in hex

  # Age after which a never-activated local account is considered abandoned
  # and eligible for purging by the daily task. Configurable via env var.
  UNACTIVATED_ACCOUNT_LIFETIME = Integer(
    ENV['BADGEAPP_UNACTIVATED_USER_DAYS'] || '7', 10
  ).days

  # For tests
  TEST_EMAIL_ENCRYPTION_KEY = '1' * DIGITS_OF_EMAIL_ENCRYPTION_KEY
  TEST_EMAIL_BLIND_INDEX_KEY = '2' * DIGITS_OF_EMAIL_BLIND_INDEX_KEY

  # Email addresses are stored as encrypted values using Rails' built-in
  # Active Record Encryption. Deterministic encryption with ignore_case
  # enables case-insensitive querying while preserving the original case
  # in original_email.
  # Usage: User.where(email: 'test@example.org')
  # or:    User.where(email: 'test@example.org', provider: 'local')
  encrypts :email, deterministic: true, ignore_case: true

  scope :created_since, (
    lambda do |time|
      where(User.arel_table[:created_at].gteq(time))
    end
  )

  scope :updated_since, (
    lambda do |time|
      where(User.arel_table[:updated_at].gteq(time))
    end
  )

  validates :name, presence: true, length: { maximum: 50 }

  validates :email, presence: true, length: { maximum: 255 }, email: true

  # We check uniqueness of local account email addresses *both* here in
  # the model *and* also directly in the database.
  # The database also enforces this uniqueness through
  # the index `email_local_unique` in file `db/schema.rb`.
  # We also perform a uniqueness check here in the model,
  # because it provides better error messages
  # and works regardless of the underlying RDBMS.  The RDBMS-level index
  # check, however, is immune to races where partial indexes
  # are supported (PostgreSQL does support them) and
  # because the RDBMS is the final arbiter of data validations.
  validates :email, uniqueness: { scope: :provider, case_sensitive: false },
                    if: ->(u) { u.provider == 'local' }

  # Validate passwords; this is obviously security-related.
  # We directly control validations instead of using the default
  # validations in "has_secure_password", so that users can edit profiles.
  # In particular, we have to enable "confirmation: true" since that is
  # no longer checked by "has_secure_password".
  # The "allow_nil" means that updates may have an empty "password" field,
  # which will be interpreted as "do not change the password".
  # This is important for GitHub users, who don't give us passwords.
  # Local accounts have no password until they're activated.
  # Non-nil passwords (which are *required* when activating a local account,
  # and also occur on password changes) must pass these validations,
  # including the bad-password check.
  validates :password,
            length: {
              minimum: MIN_PASSWORD_LENGTH,
              maximum: MAX_PASSWORD_LENGTH
            },
            password: true, # Apply special bad-password check
            text: true, # No control characters; see password= about null bytes
            confirmation: true,
            allow_nil: true

  # bcrypt raises an exception if it's given a null byte, and Rails calls it
  # as soon as we set a password. So don't hash such a password; instead, let
  # the validation above reject it.
  # @param new_password [String, nil] the new password
  def password=(new_password)
    if new_password.to_s.include?("\0")
      @password = new_password
    else
      super
    end
  end

  # We don't allow locale nil. There's no need to, because the record has a
  # default value (and the default is used if we don't supply a value).
  VALID_LOCALE_STRINGS = Rails.application.config.valid_locale_strings
  validates :preferred_locale, inclusion: { in: VALID_LOCALE_STRINGS }

  MAX_NICKNAME_LENGTH_GITHUB = 39
  validates :nickname, length: { maximum: MAX_NICKNAME_LENGTH_GITHUB },
            if: :github_user?

  # Returns the hash digest of the given string using BCrypt.
  # Uses minimum cost for testing, normal cost for production.
  # @param string [String] the string to hash
  # @return [String] BCrypt hash digest of the string
  def self.digest(string)
    cost =
      if ActiveModel::SecurePassword.min_cost
        BCrypt::Engine::MIN_COST
      else
        BCrypt::Engine.cost
      end
    BCrypt::Password.create(string, cost: cost)
  end

  # Verifies a password against a BCrypt hash in a centralized location.
  # This method encapsulates the password verification algorithm so it can be
  # easily changed in the future if needed.
  #
  # @param hash_digest [String] The BCrypt hash digest to verify against
  # @param password [String] The password to verify
  # @return [Boolean] True if password matches the hash, false otherwise
  def self.verify_password_against_hash?(hash_digest, password)
    # bcrypt raises an exception if given a null byte, so nothing with one
    # can match. Answering quickly is fine; it doesn't depend on the hash.
    return false if password.to_s.include?("\0")

    BCrypt::Password.new(hash_digest).is_password?(password)
  end

  # Dummy value used to do extra work when there's no user.
  # This way attackers can't determine, through timing, if a user is present
  # in the database. The value being digested is irrelevant, because when
  # this hash value is used we will *always* reject the request eventually.
  DUMMY_HASH = digest('dummy_password_for_timing_protection')

  # Finds the *local* account with this email address. Local and GitHub
  # accounts may share an address (only local addresses must be unique),
  # so a lookup by email alone can find a GitHub account instead; that could
  # let a GitHub user who set their email to someone else's address block
  # that person's local signup, activation, and password reset.
  # Use this for every lookup of a local account by email.
  # @param email [String] the email address
  # @return [User, nil] the local account, or nil if there isn't one
  def self.find_local_by_email(email)
    find_by(provider: 'local', email: email)
  end

  # Authenticates a local user by email and password in constant time.
  # This prevents timing attacks from enumerating present email addresses.
  # Returns the authenticated user if credentials are valid, nil otherwise.
  #
  # @param email [String] The user's email address
  # @param password [String] The user's password
  # @return [User, nil] The authenticated user or nil if authentication fails
  def self.authenticate_local_user(email, password)
    # This call to find_by is *not* vulnerable to a timing attack
    # that would leak the presence of a given local user email address.
    # The database has a partial index on provider 'local', as you can verify
    # in file db/schema.rb table "users" index "email_local_unique_bidx".
    # Since it's indexed, the search is essentially instantaneous and has
    # the same amount of time whether or not the email address is present.
    # We enforce uniqueness among local email addresses, so it's never a large
    # number of records (it's at most one).
    user = find_local_by_email(email)

    # Users have no password until they activate their account.
    password_digest = user&.password_digest.presence

    # Always do *one* crypto comparison, eliminating timing attacks. If the
    # user doesn't exist, or has no password yet, compare to a dummy hash
    # and ignore the result; otherwise timing could reveal that.
    authenticated = verify_password_against_hash?(password_digest || DUMMY_HASH, password)
    user if password_digest && authenticated
  end

  # Finds an unactivated user by email and validates their activation token in constant time.
  # Prevents timing attacks from enumerating email addresses during account activation.
  #
  # @param email [String] The user's email address
  # @param token [String] The activation token to verify
  # @return [User, nil] The unactivated user if valid, nil otherwise
  def self.find_unactivated_by_valid_token(email, token)
    user = find_local_by_email(email)
    unactivated = user && !user.activated?
    if unactivated
      token_valid = user.authenticated?(:activation, token)
    else
      # Always perform BCrypt to prevent timing-based user enumeration
      verify_password_against_hash?(DUMMY_HASH, token)
      token_valid = false
    end
    user if unactivated && token_valid
  end

  # Creates a new user from OAuth authentication data.
  # Sets the user as activated and sends a welcome email if email is provided.
  # @param auth [Hash] OAuth authentication hash containing provider, uid, info
  # @return [User] the created and saved user instance
  def self.create_with_omniauth(auth)
    # We'll enforce some limits to prevent serious bugs in the GitHub response
    # Use a local variable, never `@user` in a class method that's shared
    # by every thread, else overlapping signups could get each other's user.
    user = User.new(
      provider: auth[:provider], uid: auth[:uid],
      name: auth[:info][:name]&.slice(0, 255),
      email: auth[:info][:email]&.slice(0, 255),
      nickname: auth[:info][:nickname]&.slice(0, MAX_NICKNAME_LENGTH_GITHUB),
      activated: true
    )
    # GitHub is a trusted service for us, so not validating its info
    # isn't a problem. If GitHub becomes malicious, validations
    # won't save us. The calls above to `slice` limit the
    # length of what GitHub sends that we accept.
    user.save!(validate: false)
    user.send_github_welcome_email if user.email
    user
  end

  # Activates an account by setting activated flag and timestamp.
  # @return [Boolean] true if save was successful
  def activate
    self.activated = true
    self.activated_at = Time.zone.now
    save!
  end

  # Sends activation email and records the time sent to limit resends.
  # @return [Boolean] true if save was successful
  def send_activation_email
    UserMailer.account_activation(self).deliver_now
    self.activation_email_sent_at = Time.zone.now
    save!(touch: false)
  end

  # Sets the password reset attributes including token, digest, and timestamp.
  # @return [Boolean] true if save was successful
  def create_reset_digest
    self.reset_token = User.new_token
    self.reset_digest = User.digest(reset_token)
    self.reset_sent_at = Time.zone.now
    save!(touch: false)
  end

  # Sends password reset email to the user.
  # @return [Mail::Message] the delivered email message
  def send_password_reset_email
    UserMailer.password_reset(self).deliver_now
  end

  # Sends welcome email to GitHub users.
  # @return [Mail::Message] the delivered email message
  def send_github_welcome_email
    UserMailer.github_welcome(self).deliver_now
  end

  # Returns the decrypted email address or error message if decryption fails.
  # @return [String] the email address or 'CANNOT_DECRYPT' if decryption fails
  def email_if_decryptable
    # Calling `email` on a record with `ignore_case: true` reads `original_email`
    # when `email` is encrypted; also ensure `email` itself can be decrypted.
    type_for_attribute(:email).deserialize(ciphertext_for(:email))
    email
  rescue OpenSSL::Cipher::CipherError, ActiveRecord::Encryption::Errors::Decryption
    'CANNOT_DECRYPT'
  end

  # Can we actually deliver mail to this user's address?
  #
  # This asks only whether an address exists and is usable, never whether
  # the user wants a particular message; that is important_notifications?
  # and its kin.  It is the single place that question is answered, so
  # that a caller deciding whether to send cannot disagree with the
  # mailer that does the sending.  They did disagree: the notification
  # loop tested only that encrypted_email was present, while the mailers
  # also rejected an address that would not decrypt or had no "@", so an
  # owner failing the second test but not the first was recorded as
  # emailed when no mail existed.  See docs/warning_failures.md.
  #
  # @return [Boolean] true if we have a usable address for this user
  def deliverable_email?
    address = email_if_decryptable
    address.present? && address != 'CANNOT_DECRYPT' &&
      address.include?('@')
  end

  # Returns true if email search functionality is available.
  # Email search requires the production blind index key to work correctly.
  # In development without EMAIL_BLIND_INDEX_KEY, searches will fail to match
  # production data, so we disable email search in that case.
  # In test environment, uses TEST_EMAIL_BLIND_INDEX_KEY which works fine.
  # @return [Boolean] true if email search will work
  def self.email_search_available?
    # Email search unavailable only in development without production keys
    !Rails.env.development? || ENV['EMAIL_BLIND_INDEX_KEY'].present?
  end

  # Returns true if email decryption functionality is available.
  # Email decryption requires the production encryption key to work correctly.
  # In development without EMAIL_ENCRYPTION_KEY, decryption will fail on
  # production data, so we disable email decryption in that case.
  # In test environment, uses TEST_EMAIL_ENCRYPTION_KEY which works fine.
  # @return [Boolean] true if email decryption will work
  def self.email_decryption_available?
    # Email decryption unavailable only in development without production keys
    !Rails.env.development? || ENV['EMAIL_ENCRYPTION_KEY'].present?
  end

  # Checks if the user has admin role.
  # @return [Boolean] true if user role is 'admin'
  def admin?
    role == 'admin'
  end

  # Checks if the user is allowed to login now.
  # Returns true if can_login_starting_at is null or has passed.
  # Returns false if we are still in cooloff period or account is unactivated.
  # @return [Boolean] true if login is allowed now
  def login_allowed_now?
    return false unless activated?

    start_time = can_login_starting_at
    start_time.blank? || Time.zone.now >= start_time
  end

  # Generates a new random URL-safe base64 token.
  # @return [String] a random URL-safe base64 encoded token
  def self.new_token
    SecureRandom.urlsafe_base64
  end

  # Returns a scope of local accounts eligible for purging: never activated,
  # older than UNACTIVATED_ACCOUNT_LIFETIME, and owning no projects or
  # additional rights.
  #
  # @return [ActiveRecord::Relation]
  def self.purgeable_unactivated_accounts
    cutoff = UNACTIVATED_ACCOUNT_LIFETIME.ago
    where(provider: 'local', activated: false)
      .where(users: { created_at: ...cutoff })
      .where.missing(:projects)
      .where.missing(:additional_rights)
  end

  # Delete all accounts returned by purgeable_unactivated_accounts.
  # Returns the count of deleted users.
  #
  # @return [Integer] number of accounts deleted
  def self.purge_unactivated_accounts
    scope = purgeable_unactivated_accounts
    count = scope.count
    scope.find_each(&:destroy)
    count
  end

  # Creates a remember token for persistent login sessions.
  # ONLY for local users - GitHub users must re-authenticate via OAuth.
  # Generates and stores a remember token and its digest in the database.
  #
  # @raise [ArgumentError] if called on a GitHub user
  # @return [Boolean] true if save was successful
  def remember
    if provider == 'github'
      raise ArgumentError, 'GitHub users cannot use remember tokens'
    end

    self.remember_token = User.new_token
    self.remember_digest = User.digest(remember_token)
    save!(touch: false)
  end

  # Checks if the given token matches the stored digest for the specified attribute.
  # @param attribute [String, Symbol] the attribute name (e.g., 'remember', 'activation')
  # @param token [String] the token to verify
  # @return [Boolean] true if token matches the digest
  def authenticated?(attribute, token)
    digest = public_send(:"#{attribute}_digest")
    return false if digest.nil?

    User.verify_password_against_hash?(digest, token)
  end

  # Forgets a user by clearing the remember digest.
  # @return [Boolean] true if save was successful
  def forget
    self.remember_digest = nil
    save!(validate: false, touch: false)
  end

  # Checks if a password reset request has expired (older than 2 hours).
  # @return [Boolean] true if password reset has expired
  def password_reset_expired?
    reset_sent_at < 2.hours.ago
  end

  # Re-encrypts the user's email address with a new encryption key.
  # Note that this will reset the IV, since we do *NOT* want to reuse IVs.
  # This does not SAVE the user data - do a save afterwards if you want that!
  # This will raise an exception if the old key doesn't work.
  # @param old_key [String] the old encryption key used to decrypt the email
  # @param old_salt [String] the old key derivation salt (default: current salt)
  # @return [Boolean] true if the address was re-encrypted; false if there was
  #   no new-format address to re-encrypt (e.g. a row the migration has not
  #   copied yet), so callers can tell "done" from "not applicable"
  # @raise [OpenSSL::Cipher::CipherError] if the old key is incorrect
  # This is an action that re-encrypts and reports whether it did; a
  # trailing "?" would wrongly suggest it has no side effects.
  # rubocop:disable-next Naming/PredicateMethod
  def rekey(old_key, old_salt = ActiveRecord::Encryption.config.key_derivation_salt)
    ct = ciphertext_for(:original_email)
    return false if ct.blank?

    old_provider = build_key_provider(old_key, old_salt)
    old_email_address = ActiveRecord::Encryption.encryptor.decrypt(
      ct, key_provider: old_provider
    )
    %i[encrypted_email encrypted_email_iv email_bidx email original_email].each do |field|
      self[field] = nil
    end
    clear_attribute_changes(%i[email original_email])
    self.email = old_email_address
    true
  end

  # Rekeys and saves every user's email address. A user whose address
  # already decrypts under the current keys counts as done, so this is
  # safe to re-run after an interruption.
  # @param old_key [String] the old encryption key
  # @param old_salt [String] the old key derivation salt
  # @return [Array<Integer>] ids of users that could not be rekeyed
  def self.rekey_all(old_key, old_salt)
    failed_ids = []
    find_each do |user|
      # rekey returns false for rows the migration has not copied yet (no
      # new-format address). Those are not "rekeyed", so don't claim so;
      # they are simply left untouched and are not failures either.
      next unless user.rekey(old_key, old_salt)

      user.save!
      Rails.logger.info "Rekeyed email address of user id #{user.id}"
    rescue OpenSSL::Cipher::CipherError, ActiveRecord::Encryption::Errors::Decryption
      next if user.email_if_decryptable != 'CANNOT_DECRYPT'

      Rails.logger.info "Cannot rekey user #{user.id}"
      failed_ids << user.id
    end
    failed_ids
  end

  GRAVATAR_PREFIX = 'https://secure.gravatar.com/avatar/'

  # Returns URL for Gravatar lookup based on email MD5 hash.
  # This is the real Gravatar URL used for local users.
  # Returns bogus URL if email cannot be decrypted.
  # @param decryption_available [Boolean, nil] Override for decryption check
  #   (mainly for testing)
  # @return [String] the Gravatar URL for lookup
  def lookup_gravatar_url(decryption_available: nil)
    decryption_available = self.class.email_decryption_available? if decryption_available.nil?

    if decryption_available && deliverable_email?
      GRAVATAR_PREFIX + Digest::MD5.hexdigest(email_if_decryptable.downcase)
    else
      GRAVATAR_PREFIX + BOGUS_GRAVATAR_MD5
    end
  end

  BOGUS_GRAVATAR_MD5 = '0' * 32

  # Returns URL for Gravatar image suitable for public sharing.
  # Uses real Gravatar URL if use_gravatar is true, otherwise uses bogus hash.
  # This prevents sharing the email MD5 unless explicitly allowed.
  # @return [String] the public-safe Gravatar URL
  def revealable_gravatar_url
    if use_gravatar
      lookup_gravatar_url
    else
      GRAVATAR_PREFIX + BOGUS_GRAVATAR_MD5
    end
  end

  # Returns avatar URL for use in img src attribute.
  # Returns GitHub avatar for GitHub users, Gravatar for others.
  # This URL must return an image with the correct size (80px).
  # @return [String] the avatar URL
  def avatar_url
    if provider == 'github'
      "https://avatars.githubusercontent.com/#{nickname}?size=80"
    else
      revealable_gravatar_url + '?d=mm&size=80'
    end
  end

  # Seconds to wait for Gravatar. Users may be waiting too, so keep it short.
  GRAVATAR_TIMEOUT = 3

  GRAVATAR_EXISTS_BY_CODE = { 200 => true, 404 => false }.freeze

  # Checks if a Gravatar exists for this user's email address.
  # Uses HTTP HEAD request with ?d=404 to force 404 if no Gravatar exists.
  # @return [Boolean, nil] true if Gravatar exists, or nil if we can't tell
  #   (e.g., Gravatar is down or is limiting our requests)
  def gravatar_exists?
    # The ?d=404 forces "not found" error code if none is found.
    # We use "head" because we don't need the full data at this point.
    code = HTTParty.head(lookup_gravatar_url + '?d=404', timeout: GRAVATAR_TIMEOUT).code
    Rails.logger.info { "Gravatar check got code #{code}" } unless GRAVATAR_EXISTS_BY_CODE.key?(code)
    GRAVATAR_EXISTS_BY_CODE[code] # nil for any other code
  rescue StandardError => e
    # An external service can fail in many ways (e.g., a malformed reply), and
    # none of them should stop users from saving. We expect some failures, so
    # this is only "info".
    Rails.logger.info { "Gravatar check failed: #{e.class}" }
    nil
  end

  # Correct use_gravatar for local users, since they can add or remove a
  # Gravatar without telling us. If we can't tell, we change nothing.
  # @return [void]
  def self.fix_use_gravatar
    where(provider: 'local').find_each do |user|
      exists = user.gravatar_exists?
      next if exists.nil? || exists == user.use_gravatar

      # This isn't a change by the user, so don't change updated_at.
      # rubocop:disable-next Rails/SkipsModelValidations
      user.update_column(:use_gravatar, exists)
    end
  end

  # Creates and assigns the activation token and digest for email verification.
  # Called before user creation to set up account activation.
  # @return [void]
  def create_activation_digest
    self.activation_token  = User.new_token
    self.activation_digest = User.digest(activation_token)
  end

  private

  def build_key_provider(secret_key, salt)
    key_generator = ActiveSupport::KeyGenerator.new(
      secret_key,
      hash_digest_class: ActiveRecord::Encryption.config.hash_digest_class
    )
    derived_secret = key_generator.generate_key(
      salt, ActiveRecord::Encryption.cipher.key_length
    )
    ActiveRecord::Encryption::KeyProvider.new(
      [ActiveRecord::Encryption::Key.new(derived_secret)]
    )
  end

  def github_user?
    provider == 'github'
  end
end
