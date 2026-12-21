# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

# One row per active login (docs/login-session.md section 3). This has
# nothing to do with Rack's own session mechanism (the "session_id" key
# ApplicationController::SESSION_BOOKKEEPING_KEYS tracks); it's our own
# server-side record of one login, keyed from session[:login_session_id],
# a separate random id we mint ourselves. See design doc section 6.6 for
# why the two are deliberately kept distinct.
class LoginSession < ApplicationRecord
  extend HexKeyManagement

  belongs_to :user

  DIGITS_OF_SESSION_ID_HMAC_KEY = 256 / 8 * 2 # 256-bit HMAC key in hex

  # For tests. '3' is unused by User's two existing keys ('1', '2'), so a
  # copy-paste error between the three is easy to spot.
  TEST_SESSION_ID_HMAC_KEY = '3' * DIGITS_OF_SESSION_ID_HMAC_KEY

  # The raw session id, set only right after #create_for and never
  # persisted (there is no session_id column, only session_id_digest).
  # Exists so a caller that just created a row (log_in,
  # try_remember_token_login) gets both the row and the cookie value from
  # one call, instead of creating a row and then querying it back.
  attr_reader :raw_session_id

  # Raw HMAC key bytes, computed once at class-load (see
  # HexKeyManagement#hex_key: findings #8 and #9).
  SESSION_ID_HMAC_KEY = hex_key(env_var: 'SESSION_ID_HMAC_KEY',
                                test_value: TEST_SESSION_ID_HMAC_KEY)

  def self.digest(session_id)
    OpenSSL::HMAC.hexdigest('SHA256', SESSION_ID_HMAC_KEY, session_id)
  end

  # @param user [User] the user this session belongs to
  # @param ip_address [String] the client IP address at login
  # @param user_agent [String] the client's User-Agent header
  # @return [LoginSession] the created row; #raw_session_id holds the
  #   raw session id to store in the client's cookie
  def self.create_for(user, ip_address:, user_agent:)
    session_id = User.new_token # reuse, don't reinvent (design doc section 5)
    login_session = create!(
      user: user,
      session_id_digest: digest(session_id),
      last_used_at: Time.now.utc,
      ip_address: ip_address,
      user_agent: user_agent
    )
    login_session.instance_variable_set(:@raw_session_id, session_id)
    login_session
  end

  # @param session_id [String, nil] the raw session id from the cookie
  # @return [LoginSession, nil] the matching row, or nil if not found
  def self.find_by_session_id(session_id)
    return if session_id.blank?

    find_by(session_id_digest: digest(session_id))
  end

  def idle_expired?
    last_used_at < SessionsHelper::SESSION_TTL.ago.utc
  end

  def absolutely_expired?
    created_at < SessionsHelper::ABSOLUTE_SESSION_AGE.ago.utc
  end

  # How long purge_stale keeps expired rows. They can't log anyone in, but
  # they identify who may stash a submission after being logged out
  # (docs/login-session-bind-stash.md).
  PURGE_GRACE = 14.days

  # Deletes every row expired for longer than PURGE_GRACE (the same two
  # conditions as #idle_expired?/#absolutely_expired?, expressed as SQL
  # since this runs over every row, not one at a time). Live requests
  # already reject both cases in
  # ApplicationController#setup_authentication_state; this only stops
  # the rows from accumulating, it doesn't enforce the expiry itself.
  # @return [Integer] number of rows deleted
  def self.purge_stale
    where(
      'last_used_at < :idle OR created_at < :absolute',
      idle: (SessionsHelper::SESSION_TTL + PURGE_GRACE).ago.utc,
      absolute: (SessionsHelper::ABSOLUTE_SESSION_AGE + PURGE_GRACE).ago.utc
    ).delete_all
  end
end
