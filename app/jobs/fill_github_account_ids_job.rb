# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

# Records the GitHub account IDs of projects that have none, quietly.
# This takes about a day, so it's continuable: after each project, if the
# worker is stopping (e.g., a dyno restart), it stops and requeues itself.
# The database records what's done, so it then continues with what's left.
# See docs/github-edit-rights.md.
class FillGithubAccountIdsJob < ApplicationJob
  include ActiveJob::Continuable

  queue_as :default

  def perform
    step :fill do |step|
      Project.fill_github_account_ids { step.checkpoint! }
    end
  end
end
