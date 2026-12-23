# frozen_string_literal: true

# Copyright the OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'
require 'minitest/mock'

# Rate limits declared with ApplicationController.rate_limit_create.
# They're in the controllers (not Rack::Attack) so that every path that
# routes to an action counts, e.g., "/en/login.html" and "/en//login"
# as well as "/en/login". Rack::Attack's exact-path matching missed those,
# letting attackers bypass the limits.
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

  setup do
    # Counts live in Rails.cache, which outlives a single test.
    Rails.cache.delete_matched(/\Arate-limit:/)
  end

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

  test 'rate limits are off outside production' do
    assert_not ApplicationController.rate_limits_enabled?
    7.times do
      post_login('/en/login', 'victim@example.org')
      assert_not_equal 429, response.status
    end
  end
end
