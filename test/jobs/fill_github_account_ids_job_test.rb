# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'
require 'minitest/mock'
require 'active_job/continuation/test_helper'

class FillGithubAccountIdsJobTest < ActiveJob::TestCase
  include ActiveJob::Continuation::TestHelper

  test 'fills quietly, and continues where it stopped if interrupted' do
    Project.update_all(repo_url: nil)
    first, second = projects(:one, :two).map(&:reload).sort_by(&:id)
    first.update_columns(repo_url: 'https://github.com/alice/first')
    second.update_columns(repo_url: 'https://github.com/alice/second')
    stub_github_repo_api('alice/first', account_id: 111)
    stub_github_repo_api('alice/second', account_id: 222)

    Project.stub(:sleep, nil) do
      FillGithubAccountIdsJob.perform_later
      # Stop (as on a dyno restart) once the first project is done.
      interrupt_job_during_step(FillGithubAccountIdsJob, :fill) do
        assert_output('', '') { perform_enqueued_jobs }
      end
      assert_equal 111, first.reload.repo_github_account_id
      assert_nil second.reload.repo_github_account_id

      perform_enqueued_jobs # The requeued job continues
      assert_equal 222, second.reload.repo_github_account_id
      assert_no_enqueued_jobs
    end
  end

  test 'retry_if_failed retries only a failed job' do
    assert_not FillGithubAccountIdsJob.retry_if_failed # No job yet
    job = SolidQueue::Job.create!(
      queue_name: 'default', class_name: 'FillGithubAccountIdsJob', arguments: {}
    )
    assert_not FillGithubAccountIdsJob.retry_if_failed # Ready, not failed
    job.ready_execution.destroy!
    job.failed_with(SolidQueue::Processes::ProcessPrunedError.new(Time.current))
    assert FillGithubAccountIdsJob.retry_if_failed
    assert_equal :ready, job.reload.status
  end
end
