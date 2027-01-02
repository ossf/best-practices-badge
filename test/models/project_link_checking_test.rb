# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'
require 'minitest/mock'

# Project's broken-link checking (ProjectLinkChecking). The scenarios
# follow the "Tests" section of docs/broken_link_checking_plan.md.
# rubocop:disable-next Metrics/ClassLength
class ProjectLinkCheckingTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  DAY0 = Date.new(2026, 12, 1)
  DOC = 'https://public.example.org/doc'
  HOME = 'https://www.example.org/' # perfect_passing's homepage, normalized
  REPO = 'https://www.example.org/code3'

  # Hosts in the canaries and fixtures
  EXTRA_HOSTS = %w[github.com www.google.com www.nasa.gov api.rubyonrails.org].freeze

  setup do
    stub_link_check_dns(*EXTRA_HOSTS)
    @project = projects(:perfect_passing)
    # Met, and N/A, cite DOC (written with a fragment); Unmet cites it too.
    @project.update_columns(
      contribution_justification: "See #{DOC}#how.",
      crypto_published_status: CriterionStatus::NA,
      crypto_published_justification: "No crypto; #{DOC}",
      crypto_working_status: CriterionStatus::UNMET,
      crypto_working_justification: "See #{DOC}"
    )
  end

  def apply(results, day, **)
    @project.apply_link_results(results, today: DAY0 + day, **)
  end

  # Fail on days 0, 3, and 6 (Confirmed), then 20 (Final, by default).
  def fail_until_final(*urls)
    results = urls.index_with(:fail)
    [0, 3, 6].each { |day| apply(results, day) }
    apply(results, 20)
  end

  def entries
    LinkFailureState.parse(@project.reload.pending_findings)
  end

  def purge_jobs
    enqueued_jobs.count { |job| job['job_class'] == 'PurgeCdnProjectJob' }
  end

  test 'urls in use: base URLs and Met or N/A justifications' do
    in_use = @project.link_urls_in_use
    assert_equal [DOC, HOME, REPO].to_set, in_use
    @project.homepage_url = 'not a URL'
    assert_not_includes @project.base_link_urls.keys, HOME
  end

  test 'failures confirm silently; Final marks justifications, once' do
    original = @project.contribution_justification
    assert_equal({ confirmed: {}, final: {} }, apply({ DOC => :fail }, 0))
    assert_equal 1, entries[DOC][:failures]
    assert_equal DAY0 + 3, @project.recheck_due_on
    apply({ DOC => :fail }, 3)
    assert_equal({ DOC => nil }, apply({ DOC => :fail }, 6)[:confirmed])
    assert_equal 1, @project.reload.unreported_broken_link_warning
    assert_equal original, @project.contribution_justification

    updated_at = @project.updated_at
    assert_difference -> { @project.versions.count } => 1, -> { purge_jobs } => 2 do
      assert_equal({ DOC => nil }, apply({ DOC => :fail }, 20)[:final])
    end
    @project.reload
    marker = "// 🔗💥 Broken link (FAILED): <#{DOC}#how>, detected 2026-12-01. "
    assert_equal "#{marker}#{original}", @project.contribution_justification
    assert_equal CriterionStatus::UNKNOWN, @project.contribution_status
    assert_equal CriterionStatus::NA, @project.crypto_published_status
    assert_equal CriterionStatus::UNMET, @project.crypto_working_status
    assert @project.crypto_working_justification.start_with?('// 🔗💥')
    assert_equal 'in_progress', @project.badge_level
    assert_operator @project.unreported_badge_loss, :>, 0
    assert_equal '0', @project.versions.last.whodunnit
    assert_equal updated_at, @project.updated_at
    assert_nil entries[DOC]

    # No repeats: the markers cover DOC, so it's no longer in use.
    assert_no_difference -> { @project.versions.count } do
      assert_equal({ confirmed: {}, final: {} }, apply({ DOC => :fail }, 23))
    end
    # Citing it again in normal text starts over.
    @project.update!(contribution_justification: "Now #{DOC}", contribution_status: CriterionStatus::MET)
    apply({ DOC => :fail }, 30)
    assert_equal 1, entries[DOC][:failures]
  end

  test 'an answer survives until its last link is Final' do
    other = 'https://public.example.org/other'
    text = "See #{DOC} and #{other}"
    @project.update_columns(contribution_justification: text)
    fail_until_final(DOC)
    @project.reload
    marker = "// 🔗💥 Broken link (FAILED): <#{DOC}>, detected 2026-12-01."
    assert_equal "#{text}\n\n#{marker}", @project.contribution_justification
    assert_equal CriterionStatus::MET, @project.contribution_status
    contribution = Criteria['0'][:contribution]
    assert_equal :criterion_passing, @project.get_criterion_result(contribution)
    assert_not_includes @project.link_urls_in_use, DOC

    [30, 33, 36].each { |day| apply({ other => :fail }, day) }
    assert_equal CriterionStatus::MET, @project.reload.contribution_status
    apply({ other => :fail }, 50)
    assert @project.reload.contribution_justification.start_with?("// 🔗💥 Broken link (FAILED): <#{other}>")
    assert_equal CriterionStatus::UNKNOWN, @project.contribution_status
  end

  test 'an answer is lost if all its links become Final together' do
    other = 'https://public.example.org/other'
    @project.update_columns(contribution_justification: "See #{DOC} and #{other}")
    fail_until_final(DOC, other)
    assert_equal CriterionStatus::UNKNOWN, @project.reload.contribution_status
    assert @project.contribution_justification.start_with?('// 🔗💥')
  end

  test 'optionally, only criteria that require a URL lose their answers' do
    criteria = %i[contribution description_good]
    [false, true].each do |only_if_required|
      lost =
        criteria.map do |criterion|
          @project.answer_lost?(criterion, [DOC], [DOC], only_if_required: only_if_required)
        end
      assert_equal [true, !only_if_required], lost
    end
    assert_not @project.answer_lost?(:contribution, [DOC], [])
    assert_not ProjectLinkChecking::BROKEN_LINK_ONLY_IF_URL_REQUIRED
  end

  test 'an unrelated invalid field does not block Final' do
    # Stand in for an entry saved before we added or tightened a rule.
    @project.update_columns(name: 'x' * (Project::MAX_SHORT_STRING_LENGTH + 1)) # rubocop:disable Rails/SkipsModelValidations
    assert_not_predicate @project.reload, :valid?
    assert_equal({ DOC => nil }, fail_until_final(DOC)[:final])
    assert @project.reload.contribution_justification.start_with?('// 🔗💥')
    assert_nil @project.recheck_due_on
  end

  test 'a success at any stage clears the entry' do
    apply({ DOC => :fail }, 0)
    apply({ DOC => :ok }, 1)
    assert_nil @project.reload.pending_findings
    assert_nil @project.recheck_due_on
    [0, 3, 6].each { |day| apply({ DOC => :fail }, day) }
    apply({ DOC => :inconclusive }, 7)
    assert_equal DAY0 + 10, entries[DOC][:recheck_on]
    apply({ DOC => :ok }, 8)
    assert_empty entries
  end

  test 'Final base URLs keep their entry; one cited in justifications marks them too' do
    assert_difference -> { purge_jobs } => 2 do
      assert_equal({ HOME => :homepage_url, REPO => :repo_url }, fail_until_final(HOME, REPO)[:final])
    end
    @project.reload
    assert_equal 'https://www.example.org/code3', @project.repo_url
    assert_equal DAY0 + 20, entries[REPO][:final_on]
    assert_equal DAY0, @project.broken_base_url_since(:repo_url)
    assert_match 'Broken link (failing since 2026-12-01)',
                 ApplicationController.helpers.broken_base_url_note(@project, :repo_url)
    # The homepage is cited by every passing justification.
    assert @project.description_good_justification.start_with?('// 🔗💥')
    assert_equal CriterionStatus::UNKNOWN, @project.description_good_status

    # Still broken: re-checked every S days, with nothing more to do.
    assert_equal({ confirmed: {}, final: {} }, apply({ REPO => :fail }, 50))
    assert_equal DAY0 + 80, entries[REPO][:recheck_on]
    assert_difference -> { purge_jobs } => 2 do
      apply({ REPO => :ok }, 51)
    end
    assert_nil @project.reload.broken_base_url_since(:repo_url)
    assert_nil ApplicationController.helpers.broken_base_url_note(@project, :repo_url)
  end

  test 'entries for URLs no longer in use are dropped; others expire' do
    apply({ DOC => :fail, REPO => :fail }, 0)
    @project.update!(contribution_status: CriterionStatus::UNMET, crypto_published_status: CriterionStatus::UNMET)
    apply({ DOC => :fail }, 3)
    assert_equal [REPO], entries.keys
    apply({}, 30)
    assert_empty entries
  end

  test 'results apply to fresh data under a lock, and the owner gets a conflict' do
    stale = Project.find(@project.id)
    owner = Project.find(@project.id)
    [0, 3, 6].each { |day| apply({ DOC => :fail }, day) }
    owner.update!(contribution_justification: 'No links now.', crypto_published_justification: 'No crypto.')
    assert_equal({ confirmed: {}, final: {} }, stale.apply_link_results({ DOC => :fail }, today: DAY0 + 20))
    assert_equal 'No links now.', stale.contribution_justification
    assert_equal 'No crypto.', stale.crypto_published_justification

    # A Final while someone edits: their save gets the usual conflict.
    editor = Project.find(@project.id)
    fail_until_final(HOME) # Edits justifications citing it
    editor.name = 'Changed'
    assert_raises(ActiveRecord::StaleObjectError) { editor.save! }
  end

  test 'replace_links changes only that link, and says what it did' do
    new = 'https://public.example.org/new_doc'
    @project.update_columns(contribution_justification: "See #{DOC}#how, #{DOC}/b, and [it](#{DOC}#how).")
    apply({ DOC => :fail }, 0)
    updated_at = @project.updated_at
    @project.update_badge_percentages # The fixture's are out of date
    levels = [@project.badge_level, @project.baseline_badge_level]
    field = 'contribution_justification'
    edits = [
      [field, "#{DOC}#how", new], [field, DOC, new],
      [field, "#{DOC}/b", 'javascript:alert(1)'], [field, "#{DOC}/b", 'http://127.0.0.1/'],
      [field, "#{DOC}/b", "#{new}."], ['repo_url', REPO, new],
      [field, "#{DOC}/b", "#{new}/#{'x' * Project::MAX_TEXT_LENGTH}"]
    ]
    results = Project.replace_links(@project.id, edits)
    assert_equal "CHANGED: project #{@project.id} #{field} #{DOC}#how to #{new}", results.first
    expected = [
      "it doesn't have that link", "the new URL isn't acceptable", "the new URL isn't acceptable",
      "we can't replace just that link", "it isn't a justification", 'the result is too long'
    ]
    results.drop(1).zip(expected) { |result, reason| assert_match(/\AREJECTED \(#{reason}/, result) }

    @project.reload
    assert_equal "See #{new}, #{DOC}/b, and [it](#{new}).", @project.contribution_justification
    assert_equal updated_at, @project.updated_at
    assert_equal levels, [@project.badge_level, @project.baseline_badge_level]
    assert_equal ProjectLinkChecking::SYSTEM_USER_ID.to_s, @project.versions.last.whodunnit
    assert_equal [DOC], entries.keys # crypto_published still uses it
    assert_no_difference(-> { @project.versions.count }) { Project.replace_links(@project.id, [edits[1]]) }

    Project.replace_links(@project.id, [['crypto_published_justification', DOC, new]])
    assert_empty entries
  end

  test 'replace_links can change homepage_url, but nothing else outside justifications' do
    old = @project.homepage_url
    new = 'https://public.example.org/home'
    apply({ HOME => :fail }, 0)
    bad = "the new URL isn't acceptable"
    edits = [
      ['homepage_url', "#{old}x", new], ['homepage_url', old, 'javascript:alert(1)'], ['homepage_url', old, 'http://127.0.0.1'],
      ['homepage_url', old, "#{new}?q"], ['homepage_url', old, ''], ['homepage_url', old, nil],
      ['homepage_url', old, "#{new}/#{'x' * 300}"], ['repo_url', @project.repo_url, new], ['homepage_url', old, new]
    ]
    results = nil
    updated_at = @project.reload.updated_at
    assert_difference(-> { @project.versions.count }, 1) { results = Project.replace_links(@project.id, edits) }
    expected = ["it doesn't have that URL", *([bad] * 6), "it isn't a justification", nil]
    assert_equal(expected, results.map { |result| result[/\AREJECTED \((.*?)\): /, 1] })
    repo = @project.repo_url
    @project.reload
    assert_equal [new, repo, updated_at], [@project.homepage_url, @project.repo_url, @project.updated_at]
    assert_empty entries.keys - @project.link_urls_in_use.to_a
  end

  test 'replace_links can fix other text, and saves all edits as one version' do
    bad = 'https://public.example.org/a b' # Its reader sees a link to only the start
    fixed = 'https://public.example.org/a%20b'
    @project.update_columns(contribution_justification: "Read #{bad}, now. x x", crypto_published_justification: "See #{DOC}")
    field = 'contribution_justification'
    edits = [
      [field, bad, fixed], # We don't guess about text that isn't a link
      [field, bad, fixed, [DOC]], [field, bad, "#{fixed}\0", [fixed]], [field, bad, 'http://127.0.0.1/', ['http://127.0.0.1/']],
      [field, 'x', 'y', [fixed]], [field, '', 'y', [fixed]], [field, 'z', 'y', [fixed]],
      [field, bad, fixed, [fixed]], ['crypto_published_justification', DOC, fixed]
    ]
    results = nil
    assert_difference(-> { @project.versions.count }, 1) { results = Project.replace_links(@project.id, edits) }
    once = "it doesn't have that text exactly once"
    expected = [
      "it doesn't have that link", "it wouldn't have the links we expect", "the new text isn't acceptable",
      "the new URL isn't acceptable", once, once, once, nil, nil
    ]
    assert_equal(expected, results.map { |result| result[/\AREJECTED \((.*?)\): /, 1] })
    @project.reload
    assert_equal "Read #{fixed}, now. x x", @project.contribution_justification
    assert_equal "See #{fixed}", @project.crypto_published_justification
    assert_raises(ActiveRecord::RecordNotFound) { Project.replace_links(0, edits) }
  end

  test 'the check after a save checks only the given fields and only clears entries' do
    apply({ REPO => :fail }, 0)
    calls = []
    checker = Object.new
    checker.define_singleton_method(:url_status) do |url|
      calls << url
      url == DOC ? :fail : :ok
    end
    broken = { fail: [[:contribution_justification, "#{DOC}#how"]] }
    assert_equal broken, @project.check_links_after_save!([:contribution_justification], checker: checker)
    assert_equal [DOC], calls
    fields = %i[contribution_justification homepage_url repo_url]
    assert_equal broken, @project.check_links_after_save!(fields, checker: checker)
    assert_equal [DOC, DOC, HOME, REPO], calls
    assert_empty entries

    stub_request(:get, DOC).to_return(status: 404)
    stub_request(:get, HOME).to_return(status: 200)
    stub_request(:get, REPO).to_return(status: 200)
    assert_equal broken, @project.check_links_after_save!(fields)
    # A site too slow for this quick check isn't called broken.
    stub_request(:get, HOME).to_timeout
    Rails.cache.delete(LinkChecker.status_cache_key(HOME))
    assert_equal broken.merge(timeout: [[:homepage_url, @project.homepage_url]]),
                 @project.check_links_after_save!(fields)
    assert_nil @project.reload.pending_findings
  end

  test 'link_numbers counts every link that readers see' do
    bad = 'https://bad.example'
    numbers =
      lambda do |text|
        @project.contribution_justification = text
        @project.link_numbers([:contribution_justification], ["#{bad}/"])['contribution_justification']
      end
    assert_equal [2, 4], numbers.call("https://a.example #{bad} https://a.example [x](#{bad}#part)")
    assert_equal [1], numbers.call("`https://code.example` ![x](https://a.example/x.png) #{bad}") # Those aren't links
    # A broken-link marker is at the start or end, and has a link
    marked = ['https://a.example', '2026-12-01']
    assert_equal [2], numbers.call(LinkChecker.format_broken_suffix("https://a.example #{bad}", *marked))
    assert_equal [3], numbers.call(LinkChecker.format_broken_prefix("https://a.example #{bad}", *marked))
    assert_nil numbers.call('https://a.example')
    assert_nil numbers.call(nil)

    @project.homepage_url = bad
    assert_equal({ 'homepage_url' => [1] }, @project.link_numbers(%i[repo_url homepage_url], [bad]))
  end

  test 'which fields to check after a save' do
    all = ProjectLinkChecking::LINK_FIELDS
    # Browsers send '' for blank fields, so that isn't a change.
    @project.reload.update!(general_comments: nil)
    @project.update!(general_comments: '')
    assert @project.saved_change_to_general_comments?
    assert_equal all, @project.link_fields_to_check('0', continue: false)
    assert_empty @project.link_fields_to_check('0', continue: true)
    assert_empty @project.link_fields_to_check('permissions', continue: false)

    # A change to only an answer counts, even one that's on another form.
    @project.update!(
      name: 'New name', crypto_published_justification: 'New text',
      contribution_status: CriterionStatus::UNMET, bus_factor_status: CriterionStatus::UNMET
    )
    changed = %i[contribution_justification crypto_published_justification bus_factor_justification]
    assert_equal changed.sort, @project.link_fields_to_check('0', continue: true).sort
    form = @project.link_fields_to_check('0', continue: false)
    assert_equal changed.sort, form.first(3).sort
    assert_equal form.uniq, form
    assert_empty form - all
    assert_includes form, :homepage_url
    assert_includes form, :test_justification
    assert_not_includes form, :code_of_conduct_justification # Only silver
    # A criterion in two levels is on both forms
    %w[0 1].each do |level|
      assert_includes ProjectLinkChecking::FORM_LINK_FIELDS[level], :warnings_strict_justification
    end
  end

  test 'the batch: canary, due re-checks, rotation, summary' do
    stub_request(:get, /./).to_return(status: 200)
    stub_request(:get, DOC).to_return(status: 404)
    @project.update_columns(
      pending_findings: LinkFailureState.dump(nil, DOC => LinkFailureState.transition(nil, :fail, DAY0, base_url: false).first),
      recheck_due_on: DAY0
    )
    summary = Project.check_projects_links(today: DAY0 + 3, max_projects: 50)
    assert_nil summary[:aborted]
    assert_equal 2, entries[DOC][:failures]
    # Due projects aren't in that run's rotation.
    assert_nil @project.last_link_check_at
    assert_not_nil projects(:perfect).reload.last_link_check_at
    assert_operator summary[:counts][:ok], :>, 0
    assert_equal({ overdue: 0, oldest_overdue_days: nil }, summary.slice(:overdue, :oldest_overdue_days))
    assert_empty summary[:inconclusive_hosts]

    stub_request(:get, 'https://www.google.com/').to_return(status: 403)
    assert_no_changes -> { @project.reload.pending_findings } do
      assert_equal 'canary', Project.check_projects_links(today: DAY0 + 6, max_projects: 50)[:aborted]
    end
  end

  test 'a limit of 0 turns the rotation off' do
    stub = stub_request(:get, /./).to_return(status: 200)
    assert_empty Project.check_projects_links(today: DAY0, max_projects: 0)[:counts]
    assert_requested stub, times: ProjectLinkChecking::LINK_CANARY_URLS.size
    assert_empty Project.where.not(last_link_check_at: nil)
  end

  test 'the rotation goes by the higher level, then least recently edited' do
    # [metal percentage, baseline percentage, days since the last edit]
    expected = [[0, 300, 9], [300, 0, 8], [299, 0, 1], [120, 210, 0], [100, 0, 7], [190, 0, 6], [0, 99, 5]]
    projects = Project.limit(expected.size).to_a
    Project.where.not(id: projects).update_all(last_link_check_at: Time.now.utc)
    projects.zip(expected) do |project, (metal, baseline, days)|
      project.update_columns(
        tiered_percentage: metal, baseline_tiered_percentage: baseline,
        updated_at: days.days.ago, last_link_check_at: nil
      )
    end
    order = Project.reorder(Arel.sql(ProjectLinkChecking::LINK_CHECK_ORDER))
    assert_equal projects.map(&:id), order.limit(expected.size).ids
  end

  test "the rotation's order matches its index, so it needs no sort" do
    connection = Project.connection
    connection.execute('SET LOCAL enable_seqscan = off')
    order = ProjectLinkChecking::LINK_CHECK_ORDER
    plan = connection.select_values("EXPLAIN SELECT * FROM projects ORDER BY #{order} LIMIT 5").join("\n")
    assert_includes plan, 'Index Scan using index_projects_on_link_check_order'
    assert_not_includes plan, 'Sort'
  end

  test 'the batch: safeguard and a failing project change nothing else' do
    stub_request(:get, /./).to_return(status: 200)
    Project.stub(:link_safeguard_tripped?, true) do
      assert_equal 'safeguard', Project.check_projects_links(today: DAY0, max_projects: 50)[:aborted]
    end
    assert_nil @project.reload.last_link_check_at
    Project.stub(:find, ->(_id) { raise ActiveRecord::RecordNotFound }) do
      assert_nil Project.check_projects_links(today: DAY0, max_projects: 50)[:aborted]
    end

    @project.update_columns(recheck_due_on: DAY0)
    statistics = Project.send(:link_check_statistics, [], DAY0 + 4)
    assert_equal({ overdue: 1, oldest_overdue_days: 4 }, statistics.slice(:overdue, :oldest_overdue_days))

    fresh = { rotation: true, prior: [], results: (1..20).to_h { |n| ["u#{n}", :fail] } }
    assert Project.send(:link_safeguard_tripped?, [fresh])
    assert_not Project.send(:link_safeguard_tripped?, [fresh.merge(prior: fresh[:results].keys)])
    assert_not Project.send(:link_safeguard_tripped?, [fresh.merge(rotation: false)])
    assert_not Project.send(:link_safeguard_tripped?, [fresh.merge(results: fresh[:results].first(19).to_h)])
  end

  test 'one warning per Confirmed URL; recovered URLs are left out' do
    owner = @project.user
    owner.update!(important_notifications: true)
    [0, 3, 6].each { |day| apply({ DOC => :fail, REPO => :fail }, day) }
    stub_request(:get, DOC).to_return(status: 404)
    stub_request(:get, REPO).to_return(status: 200)
    assert_difference -> { ActionMailer::Base.deliveries.size } => 1 do
      assert_equal 1, Project.send_broken_link_notifications
    end
    mail = ActionMailer::Base.deliveries.last
    assert_equal [owner.email], mail.to
    item = "#{DOC} (used in contribution, crypto_published, crypto_working; " \
           "failing since 2026-12-01; we'll mark it broken on or after 2026-12-21)"
    assert_includes mail.text_part.body.to_s, item
    assert_includes CGI.unescapeHTML(mail.html_part.body.to_s), item
    assert_not_includes mail.text_part.body.to_s, REPO
    assert_equal [DOC], entries.keys
    assert_equal DAY0, entries[DOC][:first_failed_on]
    assert_not_nil entries[DOC][:notified_on]
    assert_equal 0, @project.unreported_broken_link_warning
    assert_equal 0, Project.send_broken_link_notifications

    # All recovered: nothing to say.
    @project.update_columns(unreported_broken_link_warning: 1)
    @project.update_columns(pending_findings: LinkFailureState.dump(nil, entries.transform_values { |e| e.except(:notified_on) }))
    stub_request(:get, DOC).to_return(status: 200)
    assert_no_difference -> { ActionMailer::Base.deliveries.size } do
      assert_equal 0, Project.send_broken_link_notifications
    end
    assert_equal 0, @project.reload.unreported_broken_link_warning
    assert_empty entries
  end

  test 'opted-out owners get no warning; it stays pending' do
    @project.user.update!(important_notifications: false)
    [0, 3, 6].each { |day| apply({ DOC => :fail }, day) }
    assert_no_difference -> { ActionMailer::Base.deliveries.size } do
      assert_equal 0, Project.send_broken_link_notifications
    end
    assert_equal 1, @project.reload.unreported_broken_link_warning
  end
end
