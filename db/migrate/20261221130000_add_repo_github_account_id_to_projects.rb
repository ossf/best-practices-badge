# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

# See docs/github-edit-rights.md.
class AddRepoGithubAccountIdToProjects < ActiveRecord::Migration[8.1]
  def up
    add_column :projects, :repo_github_account_id, :bigint,
               comment: 'ID of the GitHub account (user or organization) ' \
                        'that had repo_url when we recorded it; ' \
                        '0 if GitHub said there was no such repo'
    # Fill in existing projects in the background, which takes hours.
    # Wait, so the old release's workers (which lack this job) are gone.
    FillGithubAccountIdsJob.set(wait: 15.minutes).perform_later
  end

  def down
    remove_column :projects, :repo_github_account_id
  end
end
