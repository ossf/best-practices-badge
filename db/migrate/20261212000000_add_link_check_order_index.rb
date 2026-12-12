# frozen_string_literal: true

# Copyright the Linux Foundation, and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

# Index the ordering used by Project.check_projects_links (the background
# broken-link batch), so the batch fetches its projects via an index scan
# instead of sorting the whole projects table. The column list, order
# directions, and NULLS FIRST placement must match that method's ORDER BY
# exactly; change both together.
#
# PostgreSQL-specific: the per-column NULLS FIRST ordering has no portable
# equivalent (SQLite indexes accept only per-column ASC/DESC), and the
# batch's ORDER BY is raw SQL with the same PG semantics, so a portable
# version would lose the ordering benefit. This is a documented allowed
# exception; see the "PostgreSQL Dependencies" section of docs/design.md.
class AddLinkCheckOrderIndex < ActiveRecord::Migration[8.1]
  def change
    add_index :projects,
              %i[last_link_check_at tiered_percentage updated_at id],
              order: {
                last_link_check_at: 'asc nulls first',
                tiered_percentage: :desc,
                updated_at: :asc,
                id: :asc
              },
              name: 'index_projects_on_link_check_order'
  end
end
