# frozen_string_literal: true

# Copyright the OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'
require 'minitest/mock'

# A GitHub account may have the same email address as a local account
# (only local addresses must be unique), e.g., because a GitHub user set
# their profile email to someone else's address. That must not block the
# local account's signup, activation, or password reset, so those must
# look up only local accounts (User.find_local_by_email).
class SharedEmailTest < ActionDispatch::IntegrationTest
  EMAIL = 'user@example.com' # Matches the VCR cassette used for signup
  PASSWORD = 'a-g00d!Xpassword'

  setup do
    ActionMailer::Base.deliveries.clear
    # Like User.create_with_omniauth, which also skips validations.
    @github_user = User.new(
      provider: 'github', uid: '424242', name: 'Claimer', nickname: 'claimer',
      email: EMAIL, activated: true
    )
    @github_user.save!(validate: false)
  end

  # A lookup by email alone may return either account; PostgreSQL doesn't
  # promise an order. Runs the block with such lookups always returning
  # the GitHub account (the case that failed), so these tests don't depend
  # on row order. Other User.find_by calls are unaffected.
  def when_unscoped_email_lookups_find_github(&)
    original = User.method(:find_by)
    lookup =
      lambda do |*args, **kwargs|
        if kwargs.key?(:email) && !kwargs.key?(:provider)
          @github_user
        else
          original.call(*args, **kwargs)
        end
      end
    User.stub(:find_by, lookup, &)
  end

  def create_local_user(activated:)
    User.create!(
      provider: 'local', name: 'Local User', email: EMAIL, activated: activated,
      password: PASSWORD, password_confirmation: PASSWORD
    )
  end

  test 'local signup works when a GitHub account has the address' do
    VCR.use_cassette('valid_signup_information_with_account_activation') do
      when_unscoped_email_lookups_find_github do
        assert_difference -> { User.where(provider: 'local').count }, 1 do
          post users_path, params: {
            user: {
              name: 'Local User', email: EMAIL,
              password: PASSWORD, password_confirmation: PASSWORD
            },
            locale: :en
          }
        end
      end
    end
    assert_equal 1, ActionMailer::Base.deliveries.size
  end

  test 'activation works when a GitHub account has the address' do
    user = create_local_user(activated: false)
    when_unscoped_email_lookups_find_github do
      patch "/en/account_activations/#{user.activation_token}",
            params: { email: EMAIL, user: { password: PASSWORD, password_confirmation: PASSWORD } }
    end
    assert user.reload.activated?
  end

  test 'password reset works when a GitHub account has the address' do
    create_local_user(activated: true)
    post password_resets_path,
         params: { password_reset: { email: EMAIL }, locale: :en }
    token = assigns(:user).reset_token
    when_unscoped_email_lookups_find_github do
      get edit_password_reset_path(token, email: EMAIL, locale: :en)
      assert_template 'password_resets/edit'
      patch password_reset_path(token, locale: :en), params: {
        email: EMAIL,
        user: { password: 'An0ther-g00d!pw', password_confirmation: 'An0ther-g00d!pw' }
      }
    end
    assert_redirected_to login_path
  end
end
