# frozen_string_literal: true

# Copyright the OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'

# Pages whose URLs contain a secret must not send their URL to other
# sites (ApplicationController#hide_url_from_other_sites), but other pages
# keep our normal, more generous Referrer-Policy.
class ReferrerPolicyTest < ActionDispatch::IntegrationTest
  EMAIL = 'someone@example.org'
  TOKEN = 'a' * 22 # The shape of a real token, but not a valid one

  [
    "/en/password_resets/#{TOKEN}/edit?email=#{EMAIL}",
    "/en/account_activations/#{TOKEN}/edit?email=#{EMAIL}",
    "/en/unsubscribe?email=#{EMAIL}&issued=2026-12-01&token=#{TOKEN}"
  ].each do |url|
    test "#{url} hides its URL from other sites" do
      get url
      assert_equal 'same-origin', response.headers['Referrer-Policy']
    end
  end

  test 'other pages keep the normal referrer policy' do
    get '/en/projects'
    assert_equal 'no-referrer-when-downgrade',
                 response.headers['Referrer-Policy']
  end
end
