# frozen_string_literal: true

# Copyright the OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'
require 'minitest/mock'

# Rate limits declared with ApplicationController.rate_limit_action.
# They're in the controllers (not Rack::Attack) so that every path that
# routes to an action counts, e.g., "/en/login.html" and "/en//login"
# as well as "/en/login". Rack::Attack's exact-path matching missed those,
# letting attackers bypass the limits.
# rubocop: disable-next Metrics/ClassLength
class RateLimitsTest < ActionDispatch::IntegrationTest
  # Path spellings that route to each rate-limited create action.
  LOGIN_PATHS = %w[/en/login /en/login.html /en//login /login.html].freeze
  SIGNUP_PATHS = %w[/en/users /en/users.html /en//users].freeze
  RESET_PATHS = %w[/en/password_resets /en/password_resets.html /en//password_resets].freeze

  # Login requests with no usable email: missing, empty, blank, or a
  # crafted non-String.
  NO_EMAIL_BODIES = [
    'session[password]=x&session[provider]=local',
    'session[email]=&session[password]=x',
    'session[email]=%20%20&session[password]=x',
    'session[]=x', 'session=x', 'session[email][]=x'
  ].freeze

  # Counts live in Rails.cache, which outlives a single test. Clear them
  # afterward too, else a later test in this process that turns the limits
  # on (e.g., by setting Rails.env to production) may be refused.
  def clear_rate_limit_counts = Rails.cache.delete_matched(/\Arate-limit:/)
  setup { clear_rate_limit_counts }
  teardown { clear_rate_limit_counts }

  # With the limits on (as in production), checks that requests 0 through
  # limit - 1 made by the block are allowed and request number limit is
  # refused with a 429.
  # @param limit [Integer] the number of requests allowed
  # @yieldparam i [Integer] the request number, starting at 0
  def assert_limited_after(limit)
    ApplicationController.stub(:rate_limits_enabled?, true) do
      limit.times do |i|
        yield i
        assert_not_equal 429, response.status, "request #{i}"
      end
      yield limit
      assert_response :too_many_requests
    end
  end

  def post_login(path, email)
    post path, params: {
      session: { email: email, password: 'wrong', provider: 'local' }
    }
  end

  def post_login_body(body)
    post '/en/login', params: body,
                      headers: { 'CONTENT_TYPE' => 'application/x-www-form-urlencoded' }
  end

  def cycle(list, i) = list[i % list.length]

  # Updates a GitHub account's profile as the admin (already logged in).
  # A GitHub account, so a successful update doesn't contact Gravatar.
  def update_user(fixture, user_params)
    patch "/en/users/#{users(fixture).id}", params: { user: user_params }
  end

  test 'per-email login limit counts every path and email spelling' do
    emails = ['victim@example.org', 'VICTIM@Example.ORG', ' victim@example.org ']
    assert_limited_after(5) { |i| post_login(cycle(LOGIN_PATHS, i), cycle(emails, i)) }
    assert_equal I18n.t('rate_limited'), response.body
    # The limit is per email: another account can still log in.
    ApplicationController.stub(:rate_limits_enabled?, true) do
      post_login('/en/login', 'someone-else@example.org')
    end
    assert_not_equal 429, response.status
  end

  # These must not share one per-email count (that would let anyone
  # block them all). We send each twice, so a shared count would exceed
  # the per-email limit even if nil and "" keys were counted separately.
  # They still count toward the per-IP limit of 20.
  test 'login requests without a usable email count only per IP' do
    assert_limited_after(20) { |i| post_login_body(cycle(NO_EMAIL_BODIES, i)) }
  end

  # It's a *rate* limit: once its period has passed, requests are allowed.
  test 'per-email login limit expires after its period' do
    assert_limited_after(5) { post_login('/en/login', 'patient@example.org') }
    travel 21.seconds
    ApplicationController.stub(:rate_limits_enabled?, true) do
      post_login('/en/login', 'patient@example.org')
    end
    assert_not_equal 429, response.status
  end

  test 'per-IP login limit counts every path spelling' do
    assert_limited_after(20) { |i| post_login(cycle(LOGIN_PATHS, i), "user#{i}@example.org") }
  end

  test 'signup is limited per IP for every path spelling' do
    # An existing account's email, so signup sends no email and doesn't
    # contact Gravatar.
    params = { user: { name: 'x', email: users(:test_user).email } }
    assert_limited_after(20) { |i| post cycle(SIGNUP_PATHS, i), params: params }
  end

  test 'password reset requests are limited per IP for every path spelling' do
    params = { password_reset: { email: 'nobody@example.org' } }
    assert_limited_after(10) { |i| post cycle(RESET_PATHS, i), params: params }
  end

  test 'profile updates are limited per account, refusing before mail' do
    log_in_as(users(:admin_user))
    ActionMailer::Base.deliveries.clear
    # A leading zero is another spelling of the same account's id.
    assert_limited_after(10) do |i|
      patch "/en/users/#{'0' * (i % 2)}#{users(:github_user).id}",
            params: { user: { name: "Name #{i}" } }
    end
    assert_equal 10, ActionMailer::Base.deliveries.size
  end

  test 'profile updates are limited per submitted email across accounts' do
    log_in_as(users(:admin_user))
    accounts = %i[github_user blocked_github_user]
    emails = ['victim@example.org', 'VICTIM@Example.ORG', ' victim@example.org ']
    assert_limited_after(5) do |i|
      update_user(cycle(accounts, i), email: cycle(emails, i))
    end
  end

  test 'profile updates without an email count only per account' do
    log_in_as(users(:admin_user))
    ApplicationController.stub(:rate_limits_enabled?, true) do
      10.times do |i|
        update_user(:github_user, name: "Name #{i}")
        assert_not_equal 429, response.status, "request #{i}"
      end
    end
  end

  test 'refused profile updates do not use up the account limit' do
    ApplicationController.stub(:rate_limits_enabled?, true) do
      11.times { update_user(:github_user, name: 'Not logged in') }
      assert_response :redirect # To the login page, not refused
      log_in_as(users(:admin_user))
      update_user(:github_user, name: 'Admin')
      assert_not_equal 429, response.status
    end
  end

  test 'rate limits are off outside production' do
    assert_not ApplicationController.rate_limits_enabled?
    7.times do
      post_login('/en/login', 'victim@example.org')
      assert_not_equal 429, response.status
    end
  end
end
