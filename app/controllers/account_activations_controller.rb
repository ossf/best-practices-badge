# frozen_string_literal: true

# Copyright 2015-2017, the Linux Foundation, IDA, and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

# Handle local user account activations
class AccountActivationsController < ApplicationController
  # The URLs contain a secret token; see hide_url_from_other_sites.
  before_action :hide_url_from_other_sites

  # Time in seconds after activating local account before login allowed.
  LOCAL_LOGIN_COOLOFF_TIME =
    Integer(ENV['LOCAL_LOGIN_COOLOFF_TIME'] || '3600', 10)

  # Activation tokens are SecureRandom.urlsafe_base64: [A-Za-z0-9_-] only.
  VALID_TOKEN_RE = /\A[A-Za-z0-9_-]{10,128}\z/

  # Show the activation confirmation page. We do NOT activate here, so
  # email clients that auto-fetch URLs (e.g., to pre-validate linked pages)
  # cannot activate accounts on behalf of users who never saw the email.
  def edit
    activation_params = params.permit(:email, :token)
    @token = activation_params[:token]
    @email = activation_params[:email]
    return if valid_activation_params?(@token, @email)

    flash[:danger] = t('account_activations.failed_activation')
    redirect_to root_url
  end

  # Process a local user account activation request (POST/PATCH).
  # The user must choose a password here, replacing the one given at signup.
  # Anyone can sign up using someone else's email address, so until now we
  # don't know that whoever chose that password can read this email.
  # rubocop:disable-next Metrics/AbcSize, Metrics/MethodLength
  def update
    activation_params = params.permit(:email, :token)
    unless valid_activation_params?(activation_params[:token], activation_params[:email])
      flash[:danger] = t('account_activations.link_invalid_or_used')
      return redirect_to login_path
    end
    user = User.find_unactivated_by_valid_token(
      activation_params[:email], activation_params[:token]
    )
    if user
      unless new_password_valid?(user)
        @token, @email = activation_params.values_at(:token, :email)
        @user = user
        return render 'edit'
      end
      user.can_login_starting_at = Time.zone.now + LOCAL_LOGIN_COOLOFF_TIME
      user.activate # This saves our result
      flash[:success] = t('account_activations.activated') + ' ' +
                        t(
                          'account_activations.delay',
                          count: LOCAL_LOGIN_COOLOFF_TIME / 3600.0
                        )
      # We do *not* log in user. This reduces the number of paths that
      # automatically log in, and increases the likelihood
      # that a user's password manager will see the password.
    else
      flash[:danger] = t('account_activations.link_invalid_or_used')
    end
    redirect_to login_path
  end

  private

  # Set the user's password to the submitted one, but don't save it yet.
  # @return [Boolean] true iff the user is valid with that password
  def new_password_valid?(user)
    submitted = hash_param(:user)
    user.password = submitted[:password].to_s
    user.password_confirmation = submitted[:password_confirmation].to_s
    return user.valid? if user.password.present?

    # Rails ignores an empty password, so we'd keep the one from signup
    user.errors.add(:password, t('password_resets.password_empty'))
    false
  end

  # Returns true iff token and email are present and match expected formats.
  def valid_activation_params?(token, email)
    token.present? && email.present? &&
      token.match?(VALID_TOKEN_RE) && email.match?(EmailValidator::EMAIL_RE)
  end
end
