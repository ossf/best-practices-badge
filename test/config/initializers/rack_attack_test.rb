# frozen_string_literal: true

# Copyright the OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'

# Badge images of every series get the faster badge rate limit; everything
# else (including badge JSON) gets the slower non-badge limit.
class RackAttackInitializerTest < ActiveSupport::TestCase
  # BADGE_REGEX_PATH is built from these suffixes, so a strange one
  # (e.g., '' would match "/projects/1/") could widen the faster limit.
  test 'every badge URL suffix is a plain lowercase word' do
    Sections::BADGE_URL_SUFFIX.each_value do |suffix|
      assert_match(/\A[a-z]+\z/, suffix)
    end
  end

  test 'badge image paths of every series match BADGE_REGEX_PATH' do
    Sections::BADGE_URL_SUFFIX.each_value do |suffix|
      assert_match Rack::Attack::BADGE_REGEX_PATH, "/projects/1/#{suffix}"
      assert_match Rack::Attack::BADGE_REGEX_PATH, "/projects/90/#{suffix}"
    end
  end

  test 'other paths do not match BADGE_REGEX_PATH' do
    [
      '/projects/1/badge.json',
      '/projects/1/baseline.json',
      '/projects/0/badge',
      '/projects/1/badges',
      '/projects/1/baseline-1',
      '/projects/1/passing',
      '/en/projects/1/badge',
      "/projects/1/badge\n/x"
    ].each do |path|
      assert_no_match Rack::Attack::BADGE_REGEX_PATH, path
    end
  end

  # Build a login-style request; body is the form-encoded POST body.
  def login_request(body, path: '/en/login', method: 'POST')
    Rack::Attack::Request.new(
      Rack::MockRequest.env_for(
        path, method: method, input: body,
        'CONTENT_TYPE' => 'application/x-www-form-urlencoded'
      )
    )
  end

  def login_key(body, **)
    Rack::Attack.login_email_key(login_request(body, **))
  end

  # Login ignores the email's case, so the per-email throttle must too;
  # otherwise each case variant gets its own allowance. We rely on
  # rack-attack's default key normalizer for that, so check it's still
  # there and still strips and downcases, as rack-attack applies it.
  test 'login email throttle key ignores case and surrounding space' do
    normalizer = Rack::Attack.throttle_discriminator_normalizer
    assert_not_nil normalizer
    expected = 'victim@example.org'
    [
      'session[email]=victim@example.org',
      'session[email]=VICTIM@Example.ORG',
      'session[email]=%20Victim@example.org%20'
    ].each do |body|
      assert_equal expected, normalizer.call(login_key(body))
    end
  end

  # Unexpected shapes must give no key (not raise, which would be a 500).
  test 'login email throttle key is nil for odd or non-login requests' do
    assert_nil login_key('session[]=x')
    assert_nil login_key('session=x')
    assert_nil login_key('session[email][]=x')
    assert_nil login_key('session[email][a]=x')
    assert_nil login_key('other=x')
    assert_nil login_key('session[email]=x@example.org', path: '/en/projects')
    assert_nil login_key('session[email]=x@example.org', method: 'GET')
  end
end
