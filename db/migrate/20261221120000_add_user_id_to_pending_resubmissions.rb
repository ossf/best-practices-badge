# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

# Binds each pending resubmission to the user whose session expired. See
# docs/login-session-bind-stash.md.
class AddUserIdToPendingResubmissions < ActiveRecord::Migration[8.1]
  def up
    # Existing rows have no user to bind to, so they can't be trusted.
    execute 'DELETE FROM pending_resubmissions'
    add_reference :pending_resubmissions, :user, null: false, index: true,
                  foreign_key: { on_delete: :cascade },
                  comment: 'The user whose expired session made this stash; ' \
                           'only that user can see or consume it'
  end

  def down
    remove_reference :pending_resubmissions, :user, index: true,
                     foreign_key: true
  end
end
