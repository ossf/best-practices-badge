# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

# Bookkeeping for broken-link checking; see docs/broken_link_checking_plan.md.
# pending_findings is JSON text (not jsonb), so the schema stays portable;
# we never query inside it.
class AddBrokenLinkNotificationFields < ActiveRecord::Migration[8.1]
  def change
    change_table :projects, bulk: true do |t|
      t.datetime :last_link_check_at,
                 comment: 'When the link-check rotation last checked the whole project'
      t.text :pending_findings,
             comment: 'JSON: findings not yet acted on, by kind ("links": see LinkFailureState)'
      t.date :recheck_due_on,
             comment: 'Earliest re-check date in pending_findings; NULL if none'
      t.integer :unreported_broken_link_warning,
                null: false, default: 0,
                comment: '1 if a confirmed broken link awaits a warning email'
      t.integer :broken_link_notification_send_attempts,
                null: false, default: 0,
                comment: 'Failed attempts to deliver the pending broken-link warning'
      t.datetime :last_broken_link_warning_sent_at,
                 comment: 'When we last delivered a broken-link warning'
    end
    add_index :projects, :recheck_due_on,
              where: 'recheck_due_on IS NOT NULL'
    add_index :projects, :id,
              where: 'unreported_broken_link_warning > 0',
              name: 'index_projects_on_unreported_broken_link_warning'
  end
end
