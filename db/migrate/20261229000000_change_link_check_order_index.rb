# frozen_string_literal: true

# Copyright the Linux Foundation, and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

# Index the new order of the daily broken-link batch: the higher of the
# project's metal and baseline levels, then least recently edited. This
# must match ProjectLinkChecking::LINK_CHECK_ORDER exactly; a test checks
# that. It's PostgreSQL-specific; see "PostgreSQL Dependencies" in
# docs/design.md.
class ChangeLinkCheckOrderIndex < ActiveRecord::Migration[8.1]
  NAME = 'index_projects_on_link_check_order'

  def up
    remove_index :projects, name: NAME
    add_index :projects,
              'last_link_check_at ASC NULLS FIRST, ' \
              '(GREATEST(tiered_percentage, baseline_tiered_percentage) / 100) DESC, ' \
              'updated_at ASC, id ASC',
              name: NAME
  end

  def down
    remove_index :projects, name: NAME
    add_index :projects,
              %i[last_link_check_at tiered_percentage updated_at id],
              order: { last_link_check_at: 'NULLS FIRST', tiered_percentage: :desc },
              name: NAME
  end
end
