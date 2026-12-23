# frozen_string_literal: true

# Copyright 2015-2017, the Linux Foundation, IDA, and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'
# See http://guides.rubyonrails.org/testing.html#testing-your-mailers

# rubocop:disable-next Metrics/ClassLength
class ReportMailerTest < ActionMailer::TestCase
  setup do
    @perfect_project = projects(:perfect_passing)
    # @user = users(:test_user)
  end

  test 'Does ReportMailer project_status_change send anything?' do
    email = ReportMailer.project_status_change(
      @perfect_project, false, true
    ).deliver_now
    assert_not ActionMailer::Base.deliveries.empty?
    # We don't want to modify the test when we reconfigure things.
    # So instead of insisting on specific values, we'll just
    # do a 'smoke test' to quickly check that it's sane.
    assert_predicate email.from, :present?
    assert_predicate email.to, :present?
    assert_predicate email.subject, :present?
  end

  # Run the block with ReportMailer constant +name+ temporarily set to
  # +value+, restoring it afterward. The destinations are constants read
  # once at load time, so changing ENV in a test wouldn't affect them.
  # This is safe because tests run in parallel processes, not threads.
  def with_report_mailer_const(name, value)
    original = ReportMailer.const_get(name)
    silence_warnings { ReportMailer.const_set(name, value) }
    yield
  ensure
    silence_warnings { ReportMailer.const_set(name, original) }
  end

  # Every report that goes to REPORT_LOG_EMAIL. Add new log reports here
  # so the tests below check both their destination and that they're
  # suppressed when there's no destination.
  def log_reports
    [
      ReportMailer.project_status_change(@perfect_project, 'in_progress', 'passing'),
      ReportMailer.report_reminder_summary([@perfect_project]),
      ReportMailer.report_project_deleted(
        @perfect_project, users(:test_user), 'No longer maintained here.'
      ),
      ReportMailer.report_broken_links_summary(broken_links_summary)
    ]
  end

  # @return [Hash] like the summary Project.check_projects_links returns
  def broken_links_summary(**changes)
    {
      confirmed: { 1 => { 'https://example.org/doc' => nil } },
      final: { 2 => { 'https://example.org/gone' => :homepage_url } },
      stopped_hosts: { 'busy.example.org' => 4 },
      counts: { ok: 9, fail: 2 }, inconclusive_hosts: [['slow.example.org', 3]],
      overdue: 5, oldest_overdue_days: 2
    }.merge(changes)
  end

  test 'broken-link summary lists what happened' do
    with_report_mailer_const(:REPORT_LOG_EMAIL, 'log-list@example.org') do
      body = ReportMailer.report_broken_links_summary(broken_links_summary).body.to_s
      [
        "* Project 1:\n  - https://example.org/doc\n",
        '- https://example.org/gone (homepage_url)', 'Results: ok 9, fail 2',
        'slow.example.org (3)', 'busy.example.org (4 URLs skipped)',
        'Overdue re-checks: 5, oldest 2 days'
      ].each { |text| assert_includes body, text }
      assert_not_includes body, 'ABORTED'
      aborted = broken_links_summary(aborted: 'canary', oldest_overdue_days: nil, overdue: 0)
      body = ReportMailer.report_broken_links_summary(aborted).body.to_s
      assert_includes body, 'ABORTED by the canary'
      assert_includes body, "Overdue re-checks: 0\n"
    end
  end

  test 'Log reports go to REPORT_LOG_EMAIL' do
    with_report_mailer_const(:REPORT_LOG_EMAIL, 'log-list@example.org') do
      log_reports.each do |mail|
        assert_equal ['log-list@example.org'], mail.deliver_now.to
      end
    end
  end

  # Negative test: with no destination we must send nothing,
  # not fail and not fall back to some other address.
  test 'Log reports are not sent when REPORT_LOG_EMAIL is blank' do
    [nil, '', '  '].each do |value|
      with_report_mailer_const(:REPORT_LOG_EMAIL, value) do
        assert_no_emails { log_reports.each(&:deliver_now) }
      end
    end
  end

  test 'Reminder summary is not sent when there are no projects' do
    assert_no_emails do
      ReportMailer.report_reminder_summary([]).deliver_now
      ReportMailer.report_reminder_summary(nil).deliver_now
    end
  end

  test 'email_owner gained metal badge uses /badge suffix' do
    email = ReportMailer.email_owner(
      @perfect_project, 'in_progress', 'passing', false, 'badge'
    ).deliver_now
    assert_not ActionMailer::Base.deliveries.empty?
    assert_includes email.body.to_s, '/badge'
    assert_not_includes email.body.to_s, '/baseline'
  end

  test 'email_owner gained baseline badge uses /baseline suffix' do
    email = ReportMailer.email_owner(
      @perfect_project, 'in_progress', 'baseline-1', false, 'baseline'
    ).deliver_now
    assert_not ActionMailer::Base.deliveries.empty?
    assert_includes email.body.to_s, '/baseline'
    assert_not_includes email.body.to_s, '/badge'
  end

  test 'warn_owner_with_user sends warning email' do
    project = projects(:one)
    project.update_column(:badge_warning_effective_date, Time.zone.today + 30)
    user = project.user
    email = ReportMailer.warn_owner_with_user(
      project, user, 'passing', 'badge'
    ).deliver_now
    assert_not ActionMailer::Base.deliveries.empty?
    assert_predicate email.from, :present?
    assert_predicate email.to, :present?
    assert_predicate email.subject, :present?
  end

  test 'warn_owner_with_user names the date when there is one' do
    project = projects(:one)
    project.update_column(:badge_warning_effective_date, Time.zone.today + 30)
    email = ReportMailer.warn_owner_with_user(
      project, project.user, 'passing', 'badge'
    ).deliver_now
    assert_includes email.body.to_s, (Time.zone.today + 30).to_s
    assert_includes email.body.to_s, 'before that date'
  end

  # A warning with no recorded date is still sent, because a fault in our
  # bookkeeping is a poor reason to leave an owner unwarned.  It must not
  # name a day it does not know: no stray "lost on ." and no dangling
  # reference to a date the message never gave.
  test 'warn_owner_with_user warns without a date when none was recorded' do
    project = projects(:one)
    assert_nil project.badge_warning_effective_date
    email = ReportMailer.warn_owner_with_user(
      project, project.user, 'passing', 'badge'
    ).deliver_now
    body = email.body.to_s
    assert_includes body, 'may be'
    assert_includes body, 'lost when updated criteria take effect'
    assert_not_includes body, 'lost on'
    assert_not_includes body, 'before that date'
  end

  test 'warn_owner_with_user sends no email for nil project' do
    before = ActionMailer::Base.deliveries.count
    ReportMailer.warn_owner_with_user(nil, users(:test_user), 'passing', 'badge').deliver_now
    assert_equal before, ActionMailer::Base.deliveries.count
  end

  test 'warn_owner_with_user sends no email for project with nil id' do
    project = Project.new
    before = ActionMailer::Base.deliveries.count
    ReportMailer.warn_owner_with_user(project, users(:test_user), 'passing', 'badge').deliver_now
    assert_equal before, ActionMailer::Base.deliveries.count
  end

  test 'warn_owner_with_user sends no email for nil user' do
    before = ActionMailer::Base.deliveries.count
    ReportMailer.warn_owner_with_user(projects(:one), nil, 'passing', 'badge').deliver_now
    assert_equal before, ActionMailer::Base.deliveries.count
  end

  test 'warn_owner_with_user sends no email when email cannot be decrypted' do
    project = projects(:one)
    user = project.user
    def user.email_if_decryptable = 'CANNOT_DECRYPT'
    before = ActionMailer::Base.deliveries.count
    ReportMailer.warn_owner_with_user(project, user, 'passing', 'badge').deliver_now
    assert_equal before, ActionMailer::Base.deliveries.count
  end

  test 'warn_owner_with_user sends no email when email lacks @' do
    project = projects(:one)
    user = project.user
    def user.email_if_decryptable = 'noemail'
    def user.email? = true
    before = ActionMailer::Base.deliveries.count
    ReportMailer.warn_owner_with_user(project, user, 'passing', 'badge').deliver_now
    assert_equal before, ActionMailer::Base.deliveries.count
  end

  test 'Monthly announcement is not sent when REPORT_MONTHLY_EMAIL is blank' do
    [nil, '', '  '].each do |value|
      with_report_mailer_const(:REPORT_MONTHLY_EMAIL, value) do
        assert_no_emails do
          ReportMailer.report_monthly_announcement(
            [[], [], []], '2015-02', project_stats(:one), project_stats(:two)
          ).deliver_now
        end
      end
    end
  end

  test 'Does the monthly announcement run?' do
    # This is a quick sanity test, not an in-depth test.
    # Use 'example.org' per RFC 2606
    awesome_projects = [
      [
        projects(:perfect_passing), projects(:perfect_silver),
        projects(:perfect)
      ], [projects(:perfect_silver), projects(:perfect)],
      [projects(:perfect)]
    ]
    email =
      with_report_mailer_const(:REPORT_MONTHLY_EMAIL, 'mytest@example.org') do
        ReportMailer.report_monthly_announcement(
          awesome_projects, '2015-02',
          project_stats(:one), project_stats(:two)
        ).deliver_now
      end
    assert_not ActionMailer::Base.deliveries.empty?
    # We don't want to modify the test when we reconfigure things.
    # So instead of insisting on specific values, we'll just
    # do a 'smoke test' to quickly check that it's sane.
    assert_predicate email.from, :present?
    assert_predicate email.to, :present?
    assert_predicate email.subject, :present?
  end
end
