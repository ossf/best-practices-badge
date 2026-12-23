# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'
require 'rake'

# The daily task must record the daily ProjectStat row *first*: later
# work, especially the slow and failure-prone link check, must not be
# able to skip it. daily lives in lib/tasks/daily.rake (not default.rake)
# so this test can load just that file: loading all of default.rake
# mid-test-run has unrelated side effects, as
# login_sessions_rake_test.rb explains.
class DailyRakeTest < ActiveSupport::TestCase
  setup do
    # Define a do-nothing environment task if needed, so daily.rake's
    # prerequisites resolve without loading Rails' own rake tasks (the
    # same trick login_sessions_rake_test.rb uses).
    unless Rake::Task.task_defined?('environment')
      Rake.application.define_task(Rake::Task, :environment) {}
    end
    unless Rake::Task.task_defined?('daily')
      load Rails.root.join('lib/tasks/daily.rake').to_s
    end
    Rake::Task['daily'].reenable
    Rake::Task['record_daily_stat'].reenable
  end

  test 'daily records the stat via a prerequisite, so it runs before the body' do
    # Rake runs prerequisites before the task body, always. Asserting the
    # prerequisite here means a future edit cannot quietly move the stat
    # recording into the body, where an earlier failure could skip it.
    # Normalize with to_s: depending on the Rake version and when the
    # prerequisite list was resolved, entries may be symbols or strings.
    assert_includes Rake::Task['daily'].prerequisites.map(&:to_s),
                    'record_daily_stat'
  end

  test 'a failing link check still leaves the daily stat recorded' do
    # Never match today's UTC day, so the monthly tasks don't run.
    old_day_for_monthly = ENV.fetch('BADGEAPP_DAY_FOR_MONTHLY', nil)
    ENV['BADGEAPP_DAY_FOR_MONTHLY'] = '0'
    # Stand in for the real check_broken_links task (defined in
    # default.rake, which this test does not load) with one that fails,
    # as a broken link check might.
    unless Rake::Task.task_defined?('check_broken_links')
      Rake::Task.define_task(:check_broken_links) do
        raise StandardError, 'link check boom'
      end
    end
    # The stat is recorded by the prerequisite, before the body raises.
    assert_difference('ProjectStat.count', 1) do
      assert_raises(StandardError) do
        capture_io { Rake::Task['daily'].invoke }
      end
    end
  ensure
    if old_day_for_monthly
      ENV['BADGEAPP_DAY_FOR_MONTHLY'] = old_day_for_monthly
    else
      ENV.delete('BADGEAPP_DAY_FOR_MONTHLY')
    end
  end
end
