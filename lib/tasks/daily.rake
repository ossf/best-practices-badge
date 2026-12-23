# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

# The daily task, in its own file (like login_sessions.rake) so a test
# can load just this file: loading all of default.rake in a test runs
# its top-level code and has unrelated side effects (see
# test/lib/tasks/login_sessions_rake_test.rb for the same pattern).

# Record the daily ProjectStat row. This is a *prerequisite* of "daily",
# so it always runs before any of daily's other work: a failure in a
# later step cannot skip it, which matters because the link check is
# slow and much more likely to fail than the other steps. It is also
# its own task, so you can record (or re-record) the stat without
# running the rest of "daily". Note that running it twice in a day
# creates two rows; each row records its created_at timestamp (which is
# indexed), so consumers that assume one row per day can pick one, e.g.,
# via ProjectStat.last_in_month.
desc 'Record the daily ProjectStat row (runs first within "daily")'
task record_daily_stat: :environment do
  ProjectStat.create!
end

# This is the task to run every day, e.g., to record statistics
# Configure your system (e.g., Heroku) to run this daily.  If you're using
# Heroku, see: https://devcenter.heroku.com/articles/scheduler
# The stat recording is a prerequisite (record_daily_stat above), so it
# is guaranteed to run first no matter what is added to this body. Keep
# failure-prone work later: the slow link check runs last, so its
# failure cannot skip the tasks above it.
desc 'Run daily tasks used in any tier, e.g., record daily statistics'
task daily: %i[environment record_daily_stat] do
  # Keep each destructive action a separate, visible statement instead of
  # hiding it inside a puts string interpolation: a line that reads as
  # logging should not be what deletes rows, or a future edit could
  # reorder or "clean up" the logging and change what gets purged.
  lifetime = User::UNACTIVATED_ACCOUNT_LIFETIME
  puts "Purging never-activated local accounts older than #{lifetime.inspect}."
  purged_accounts = User.purge_unactivated_accounts
  puts "Purged #{purged_accounts} never-activated account(s)."
  purged_sessions = LoginSession.purge_stale
  puts "Purged #{purged_sessions} stale login session(s)."
  purged_resubmissions = PendingResubmission.purge_stale
  puts "Purged #{purged_resubmissions} stale pending resubmission(s)."
  # A killed worker can't requeue the fill, so retry it here; see
  # FillGithubAccountIdsJob.retry_if_failed.
  retried_fill = FillGithubAccountIdsJob.retry_if_failed
  puts 'Retried the failed GitHub account ID fill.' if retried_fill
  day_for_monthly = (ENV['BADGEAPP_DAY_FOR_MONTHLY'] || '5').to_i
  Rake::Task['monthly'].invoke if Time.now.utc.day == day_for_monthly
  # Check links (docs/broken_link_checking_plan.md). Run last: it is
  # slow, and a failure here must not skip the tasks above.
  # Owner warning emails are sent separately by the daily 'reminders' task,
  # which calls Project.send_broken_link_notifications.
  Rake::Task['check_broken_links'].invoke
end
