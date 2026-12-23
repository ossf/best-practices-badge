# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

# Records the GitHub account IDs of projects that have none, quietly.
# This takes about a day, so it's continuable: after each project, if the
# worker is stopping (e.g., a dyno restart), it stops and requeues itself.
# The database records what's done, so it then continues with what's left.
# A killed worker can't do that, so the daily task retries it (see
# retry_if_failed). See docs/github-edit-rights.md.
class FillGithubAccountIdsJob < ApplicationJob
  include ActiveJob::Continuable

  queue_as :default

  def perform
    step :fill do |step|
      Project.fill_github_account_ids { step.checkpoint! }
    end
  end

  # @return [SolidQueue::Job, nil] the latest of these jobs, if any
  def self.latest
    SolidQueue::Job.where(class_name: name).order(:created_at).last
  end

  # Retries the latest of these jobs if it failed. When a worker is killed
  # (e.g., for using too much memory, which happens often), it can't requeue
  # the job, so solid_queue marks it failed.
  # @return [Boolean] true if it requeued the job
  # rubocop:disable-next Naming/PredicateMethod
  def self.retry_if_failed
    job = latest
    return false unless job&.failed_execution

    job.retry
    true
  end
end
