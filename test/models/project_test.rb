# frozen_string_literal: true

# Copyright 2015-2017, the Linux Foundation, IDA, and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'
require 'minitest/mock'

# rubocop:disable-next Metrics/ClassLength
class ProjectTest < ActiveSupport::TestCase
  setup do
    stub_link_check_dns
    @user = users(:test_user)
    @project_built = @user.projects.build(
      homepage_url: 'https://www.example.org',
      repo_url: 'https://www.example.org/code'
    )
    @unjustified_project = projects(:perfect_unjustified)
    @project_passing = projects(:perfect_passing)
    @project_silver = projects(:perfect_silver)
    @project_gold = projects(:perfect)
  end

  test 'should be valid' do
    assert @project_built.valid?
  end

  # A misspelled entry here would withhold nothing and publish the real
  # column silently, which is the failure this list exists to prevent.
  test 'every bookkeeping field is a real column' do
    unknown = Project::BOOKKEEPING_FIELDS - Project.column_names.to_set
    assert_empty unknown, "not projects columns: #{unknown.to_a}"
  end

  test 'user id should be present' do
    @project_built.user_id = nil
    assert_not @project_built.valid?
  end

  test 'invalid URLs should be rejected' do
    @project_built.homepage_url = 'http://127.0.0.1'
    assert_not @project_built.valid?
    assert @project_built.errors[:homepage_url].any?

    @project_built.homepage_url = 'https://www.example.org'
    @project_built.repo_url = 'https://containrrr/watchtower'
    assert_not @project_built.valid?
    assert @project_built.errors[:repo_url].any?
  end

  test '#contains_url?' do
    assert Project.new.contains_url? 'https://www.example.org'
    assert Project.new.contains_url? 'http://www.example.org'
    assert Project.new.contains_url? 'See also http://x.org.'
    assert Project.new.contains_url? 'See also <http://x.org>.'
    assert_not Project.new.contains_url? 'mailto://mail@example.org'
    assert_not Project.new.contains_url? 'abc'
    assert_not(
      Project.new.contains_url?('See also http://x for more information.')
    )
    assert_not Project.new.contains_url? 'www.google.com'
    # New regex requires a dot in the hostname to reject obvious nonsense
    assert_not Project.new.contains_url? 'http://nodothost'
  end

  # rubocop:disable-next Metrics/BlockLength
  test 'Rigorous project and repo URL checker' do
    regex = UrlValidator::URL_REGEX
    my_url = 'https://github.com/ossf/best-practices-badge'
    assert my_url =~ regex

    # Here we just the regex directly, to make sure it's okay.
    assert 'https://kernel.org' =~ regex
    assert_not 'https://' =~ regex
    assert_not 'www.google.com' =~ regex
    assert_not 'See also http://x.org for more information.' =~ regex
    assert_not 'See also <http://x.org>.' =~ regex

    # Here we use the full validator.  We stub out the info necessary
    # to create a validator instance to test (we won't really use them).
    validator = UrlValidator.new(attributes: %i[repo_url project_url])
    assert validator.url_acceptable?(my_url)
    assert validator.url_acceptable?('https://kernel.org')
    assert validator.url_acceptable?('') # Empty allowed.
    assert_not validator.url_acceptable?('https://')
    assert_not validator.url_acceptable?('www.google.com')
    assert_not validator.url_acceptable?('See also http://x.org for more.')
    assert_not validator.url_acceptable?('See also <http://x.org>.')
    assert validator.url_acceptable?('http://google.com')
    # We don't allow '?'
    assert_not validator.url_acceptable?('http://google.com?hello')
    # We do allow fragments, e.g., #
    assert_not validator.url_acceptable?('http://google.com#hello')

    # Security: Reject all IP addresses (IPv4 and IPv6) and malformed domains
    assert_not validator.url_acceptable?('http://127.0.0.1')
    assert_not validator.url_acceptable?('http://10.0.0.1')
    assert_not validator.url_acceptable?('http://192.168.1.1')
    assert_not validator.url_acceptable?('http://8.8.8.8')
    assert_not validator.url_acceptable?('http://3.6.47.234')
    assert_not validator.url_acceptable?('http://[::1]')
    assert_not validator.url_acceptable?('http://localhost')
    assert_not validator.url_acceptable?('http://127.1') # Shorthand
    assert_not validator.url_acceptable?('http://0x7f000001') # Hex bypass
    assert_not validator.url_acceptable?('http://2130706433') # Integer bypass
    assert_not validator.url_acceptable?('https://containrrr/watchtower') # Missing dot

    # Accept U+0020 (space) and U+00E9 c3 a9 "LATIN SMALL LETTER E WITH ACUTE"
    assert validator.url_acceptable?('https://github.com/linuxfoundation/' \
                                     'cii-best-practices-badge%20%c3%a9')
    # Accept U+8C0A Unicode Han Character 'friendship; appropriate, suitable'
    # encoded in UTF-8 as 0xE8 0xB0 0x8A (e8b08a); see
    # http://www.fileformat.info/info/unicode/char/8c0a/index.htm
    assert validator.url_acceptable?('https://github.com/linuxfoundation/' \
                                     '%E8%B0%8A')
    # Accept U+1000 Unicode Character 'MYANMAR LETTER KA'
    # encoded in UTF-8 as 0xE1 0x80 0x80
    # http://www.fileformat.info/info/unicode/char/1000/index.htm
    assert validator.url_acceptable?('https://github.com/linuxfoundation/' \
                                     '%e1%80%80')
    # Don't accept "c0 80", an overlong (2-byte) encoding of U+0000 (NUL).
    # Note that "modified UTF-8" does accept this.
    assert_not validator.url_acceptable?('https://github.com/linuxfoundation/' \
                                         'cii-best-practices-badge%20%c0%80')
    # Don't accept non-UTF-8, even if the individual bytes are acceptable.
    assert_not validator.url_acceptable?('https://github.com/linuxfoundation/' \
                                         'cii-best-practices-badge%eex')
    assert_not validator.url_acceptable?('https://github.com/linuxfoundation/' \
                                         'cii-best-practices-badge%ee')
    assert_not validator.url_acceptable?('https://github.com/linuxfoundation/' \
                                         'cii-best-practices-badge%ff%ff')
  end

  test 'UTF-8 validator should refute non-UTF-8 encoding' do
    validator = TextValidator.new(attributes: %i[name description])
    # Don't accept non-UTF-8, even if the individual bytes are acceptable.
    assert_not validator.text_acceptable?("The best practices badge\255")
    assert_not validator.text_acceptable?("The best practices badge\xff\xff")
    assert_not validator.text_acceptable?("The best practices badge\xee")
    assert_not validator.text_acceptable?("The best practices badge\xe4")
    # Don't accept an invalid control character
    assert_not validator.text_acceptable?("The best practices badge\x0c")
    # Reject NUL (PostgreSQL can't store it) and DEL, plus other C0 controls.
    # Built from byte values so the source file stays control-char free.
    assert_not validator.text_acceptable?("badge#{0x00.chr}here")
    assert_not validator.text_acceptable?("badge#{0x7f.chr}here")
    assert_not validator.text_acceptable?("badge#{0x01.chr}here")
    # Accept the whitespace controls we intentionally allow: tab, LF, CR.
    assert validator.text_acceptable?(
      "line1#{0x09.chr}col2#{0x0a.chr}line2#{0x0d.chr}"
    )
    # Accept ordinary UTF-8 text including multibyte code points.
    # Built from code points ("cafe" with an acute e, then a CJK character)
    # so the source stays ASCII and free of any partial-word fragments.
    # Otherwise the spelling checker will reject this.
    assert validator.text_acceptable?('The best practices badge.')
    multibyte = [0x63, 0x61, 0x66, 0xE9, 0x20, 0x65E5].pack('U*')
    assert validator.text_acceptable?(multibyte)
  end

  # rubocop:disable-next Metrics/BlockLength
  test 'test get_criterion_result returns correct values' do
    assert_equal(
      :criterion_url_required,
      @unjustified_project.get_criterion_result(Criteria['0'][:contribution])
    )
    assert_equal(
      :criterion_justification_required,
      @unjustified_project.get_criterion_result(Criteria['0'][:release_notes])
    )
    assert_equal(
      :criterion_justification_required,
      @unjustified_project.get_criterion_result(
        Criteria['0'][:test_invocation]
      )
    )
    assert_equal(
      :criterion_justification_required,
      @unjustified_project.get_criterion_result(
        Criteria['0'][:static_analysis]
      )
    )
    assert_equal(
      :criterion_barely,
      @unjustified_project.get_criterion_result(Criteria['0'][:test_most])
    )
    assert_equal(
      :criterion_failing,
      @unjustified_project.get_criterion_result(
        Criteria['1'][:crypto_certificate_verification]
      )
    )
    assert_equal(
      :criterion_unknown,
      @unjustified_project.get_criterion_result(
        Criteria['2'][:build_reproducible]
      )
    )
    assert_equal(
      :criterion_passing,
      @unjustified_project.get_criterion_result(
        Criteria['0'][:vulnerability_report_private]
      )
    )
  end

  test 'check correct badge levels are returned' do
    assert_equal 'in_progress', @unjustified_project.badge_level
    assert_equal 'passing', @project_passing.badge_level
    assert_equal 'silver', @project_silver.badge_level
    assert_equal 'gold', @project_gold.badge_level
  end

  # This test works because we don't set the higher level prereqs in the
  # fixture files.  Make sure not to change this.
  test 'check update_prereqs works correctly for level upgrades' do
    # Phase 3: Achievement status fields return raw integers (no custom readers)
    assert_equal CriterionStatus::UNMET, @unjustified_project.achieve_passing_status
    assert_equal CriterionStatus::UNMET, @project_passing.achieve_passing_status
    assert_equal CriterionStatus::UNMET, @project_passing.achieve_silver_status
    assert_equal CriterionStatus::MET, @project_silver.achieve_passing_status
    assert_equal CriterionStatus::UNMET, @project_silver.achieve_silver_status
    assert @project_silver.achieved_silver_at.blank?
    assert @project_silver.first_achieved_silver_at.blank?
    Project.update_all_badge_percentages(Criteria.keys)
    assert_equal(
      CriterionStatus::UNMET, Project.find(@unjustified_project.id).achieve_passing_status
    )
    assert_equal(
      CriterionStatus::MET, Project.find(@project_passing.id).achieve_passing_status
    )
    assert_equal(
      CriterionStatus::UNMET, Project.find(@project_passing.id).achieve_silver_status
    )
    updated_project = Project.find(@project_silver.id)
    assert_equal CriterionStatus::MET, updated_project.achieve_passing_status
    assert_equal CriterionStatus::MET, updated_project.achieve_silver_status
  end

  test 'update_prereqs works correctly for level downgrades' do
    assert_equal CriterionStatus::MET, @project_silver.achieve_passing_status
    @project_silver.update!(description_good_status: CriterionStatus::UNMET)
    assert_equal(
      CriterionStatus::UNMET, Project.find(@project_silver.id).achieve_passing_status
    )
  end

  # The number of named badge levels must be equal to the number of
  # criteria levels + 1, because projects can be "in_progress"
  test 'test all possible badge "levels/statuses" are named' do
    # Metal series: in_progress + 3 levels (passing, silver, gold)
    # Baseline series: 3 levels (baseline-1, baseline-2, baseline-3)
    metal_count = Project::CRITERIA_SERIES[:metal].size
    assert_equal metal_count + 1, Project::BADGE_LEVELS.size
    # ALL_BADGE_LEVELS should equal all criteria levels (metal + baseline)
    assert_equal metal_count + Project::CRITERIA_SERIES[:baseline].size,
                 Project::ALL_BADGE_LEVELS.size
  end

  test 'Project counts from fixtures are as expected' do
    assert_equal 4, Project.in_progress.count
    assert_equal 3, Project.passing.count
  end

  test 'test get_satisfaction_data' do
    basics = @unjustified_project.get_satisfaction_data('0', 'basics')
    assert_equal '10/13', basics[:text]
    assert_equal 'hsl(92, 100%, 50%)', basics[:color]
    reporting = @unjustified_project.get_satisfaction_data('0', 'reporting')
    assert_equal '5/8', reporting[:text]
    assert_equal 'hsl(75, 100%, 50%)', reporting[:color]
    quality = @unjustified_project.get_satisfaction_data('0', 'quality')
    assert_equal '12/13', quality[:text]
    assert_equal 'hsl(111, 100%, 50%)', quality[:color]
  end

  test 'Justification goodness' do
    # Use "send" to do unit tests of a private method.
    assert @unjustified_project.send(
      :justification_good?,
      'This is long enough.'
    )
    assert_not @unjustified_project.send(
      :justification_good?,
      '// This is a comment.'
    )
    assert_not @unjustified_project.send(:justification_good?, 'bah.')
    assert_not @unjustified_project.send(:justification_good?, '')
    assert_not @unjustified_project.send(:justification_good?, nil)
  end

  # rubocop:disable-next Metrics/BlockLength
  test 'test :skip_callbacks works as expected' do
    project_one = projects(:one)
    Project.skip_callbacks = true
    # With skip_callbacks = true there should be
    # no change to percentages on save.
    assert_no_difference [
      'Project.find(projects(:one).id).badge_percentage_0',
      'Project.find(projects(:one).id).badge_percentage_1'
    ] do
      project_one.update!(
        crypto_weaknesses_status: CriterionStatus::MET,
        crypto_weaknesses_justification: 'It is good'
      )
    end
    Project.skip_callbacks = false
    old_percentage0 = Project.find(projects(:one).id).badge_percentage_0
    old_percentage1 = Project.find(projects(:one).id).badge_percentage_1
    project_one.update!(
      warnings_strict_status: CriterionStatus::MET,
      warnings_strict_justification: 'It is good'
    )
    # Check the badge percentage changed
    assert_not_equal(
      Project.find(projects(:one).id).badge_percentage_0,
      old_percentage0
    )
    assert_not_equal(
      Project.find(projects(:one).id).badge_percentage_1,
      old_percentage1
    )
  end

  test 'compute_tiered_percentage works' do
    # Simple unit test of 'compute_tiered_percentage'
    p = Project.new
    # Very different numbers so correct answer unlikely to happen by chance
    p.badge_percentage_0 = 31
    p.badge_percentage_1 = 17
    p.badge_percentage_2 = 4
    assert_equal 31, p.compute_tiered_percentage
    p.badge_percentage_0 = 100
    assert_equal 117, p.compute_tiered_percentage
    p.badge_percentage_1 = 100
    assert_equal 204, p.compute_tiered_percentage
    p.badge_percentage_2 = 100
    assert_equal 300, p.compute_tiered_percentage
    p.badge_percentage_0 = 85
    assert_equal 85, p.compute_tiered_percentage
  end

  # If one of these tests fail, you've probably changed the criteria and
  # haven't changed the fixture values to match. The solution
  # will probably require updating test/fixtures/projects.yml
  test 'Check that fixture percentages are correct' do
    projects.each_entry do |project|
      Project::LEVEL_IDS.each do |level|
        assert_equal project["badge_percentage_#{level}"],
                     project.calculate_badge_percentage(level),
                     "Miscalculation level #{level} in project #{project.name}"
      end
    end
  end

  # =========================================================================
  # Unit tests for Project scopes - added before Rails modernization
  # These tests ensure that scope behavior remains identical when we
  # modernize from Arel syntax to Rails 7+ range syntax
  # =========================================================================

  test 'created_since scope filters projects by creation time' do
    # Create test projects with specific creation times
    old_time = 3.days.ago
    recent_time = 1.hour.ago

    old_project = Project.create!(
      user: @user,
      name: 'Old Project',
      homepage_url: 'https://old.example.com',
      repo_url: 'https://github.com/old/project',
      created_at: old_time
    )

    recent_project = Project.create!(
      user: @user,
      name: 'Recent Project',
      homepage_url: 'https://recent.example.com',
      repo_url: 'https://github.com/recent/project',
      created_at: recent_time
    )

    # Test filtering with 2.days.ago threshold
    results = Project.created_since(2.days.ago)
    assert_includes results, recent_project,
                    'Recent project should be included'
    assert_not_includes results, old_project,
                        'Old project should be excluded'

    # Test filtering with 4.days.ago threshold (should include both)
    results_all = Project.created_since(4.days.ago)
    assert_includes results_all, recent_project,
                    'Recent project should be included'
    assert_includes results_all, old_project,
                    'Old project should be included'

    # Test filtering with 30.minutes.ago threshold (should exclude both)
    results_none = Project.created_since(30.minutes.ago)
    assert_not_includes results_none, recent_project,
                        'Recent project should be excluded'
    assert_not_includes results_none, old_project,
                        'Old project should be excluded'
  end

  test 'updated_since scope filters projects by update time' do
    # Create a project and update it at a specific time
    project = Project.create!(
      user: @user,
      name: 'Test Project',
      homepage_url: 'https://test.example.com',
      repo_url: 'https://github.com/test/project'
    )

    # Update the project 2 hours ago
    travel_to(2.hours.ago) do
      project.update!(name: 'Updated Test Project')
    end

    # Create another project that hasn't been updated recently
    old_project = projects(:one) # This is from fixtures, updated in 2000

    # Test filtering
    results = Project.updated_since(3.hours.ago)
    assert_includes results, project,
                    'Recently updated project should be included'
    assert_not_includes results, old_project,
                        'Old project should be excluded'

    # Test with 1.hour.ago threshold (should exclude our test project)
    results_none = Project.updated_since(1.hour.ago)
    assert_not_includes results_none, project,
                        'Project updated 2 hours ago should be excluded'
  end

  test 'gteq scope filters projects by tiered_percentage >=threshold' do
    # Use existing fixtures that have known tiered_percentage values
    # From fixtures: tiered_percentage values are 0, 87, 113, 239, 300

    # Test filtering with 100 threshold (should include 113, 239, 300)
    results_100 = Project.gteq(100)
    passing_projects = results_100.pluck(:tiered_percentage).sort

    assert_operator passing_projects.min, :>=, 100,
                    'All results should be >= 100'
    assert_includes passing_projects, 113,
                    'Should include project with 113%'
    assert_includes passing_projects, 239,
                    'Should include project with 239%'
    assert_includes passing_projects, 300,
                    'Should include project with 300%'

    # Test filtering with 200 threshold (should include 239, 300)
    results_200 = Project.gteq(200)
    high_projects = results_200.pluck(:tiered_percentage).sort

    assert_operator high_projects.min, :>=, 200,
                    'All results should be >= 200'
    assert_includes high_projects, 239,
                    'Should include project with 239%'
    assert_includes high_projects, 300,
                    'Should include project with 300%'
    assert_equal 2, high_projects.length,
                 'Should have exactly 2 projects >= 200%'

    # Test filtering with 0 threshold (should include all projects)
    results_0 = Project.gteq(0)
    all_percentages = results_0.pluck(:tiered_percentage)
    assert_operator all_percentages.length, :>, 5,
                    'Should include multiple projects'

    # Test filtering with very high threshold (should include none)
    results_500 = Project.gteq(500)
    assert_equal 0, results_500.count, 'No projects should have >= 500%'
  end

  test 'lteq scope filters projects by tiered_percentage <=threshold' do
    # Test filtering with 100 threshold (should include 0, 87)
    results_100 = Project.lteq(100)
    low_projects = results_100.pluck(:tiered_percentage).sort

    assert_operator low_projects.max, :<=, 100,
                    'All results should be <= 100'
    assert_includes low_projects, 0, 'Should include projects with 0%'
    assert_includes low_projects, 87, 'Should include project with 87%'

    # Test filtering with 50 threshold (should include only 0)
    results_50 = Project.lteq(50)
    very_low_projects = results_50.pluck(:tiered_percentage).sort

    assert_operator very_low_projects.max, :<=, 50,
                    'All results should be <= 50'
    assert_includes very_low_projects, 0, 'Should include projects with 0%'

    # Test filtering with 500 threshold (should include all projects)
    results_500 = Project.lteq(500)
    all_percentages = results_500.pluck(:tiered_percentage)
    assert_operator all_percentages.length, :>, 5,
                    'Should include multiple projects'
  end

  test 'gteq and lteq scopes can be chained together' do
    # Test range filtering: 80% <= tiered_percentage <= 120%
    results = Project.gteq(80).lteq(120)
    range_percentages = results.pluck(:tiered_percentage).sort

    range_percentages.each do |percentage|
      assert_operator percentage, :>=, 80, "#{percentage} should be >= 80"
      assert_operator percentage, :<=, 120, "#{percentage} should be <= 120"
    end

    # Should include 87 and 113, but not 0, 239, or 300
    assert_includes range_percentages, 87,
                    'Should include project with 87%'
    assert_includes range_percentages, 113,
                    'Should include project with 113%'
  end

  test 'passing scope is equivalent to gteq(100)' do
    # The passing scope should return the same results as gteq(100)
    passing_results = Project.passing.ids.sort
    gteq_results = Project.gteq(100).ids.sort

    assert_equal gteq_results, passing_results,
                 'passing scope should equal gteq(100)'
  end

  test 'in_progress scope is equivalent to lteq(99)' do
    # The in_progress scope should return the same results as lteq(99)
    in_progress_results = Project.in_progress.ids.sort
    lteq_results = Project.lteq(99).ids.sort

    assert_equal lteq_results, in_progress_results,
                 'in_progress scope should equal lteq(99)'
  end

  test 'scope methods handle edge cases correctly' do
    # Test with nil/empty parameters (should not crash)
    assert_nothing_raised do
      Project.gteq(nil).count
      Project.lteq(nil).count
    end

    # Test with string parameters (should be converted to integers)
    string_results = Project.gteq('100').pluck(:tiered_percentage)
    integer_results = Project.gteq(100).pluck(:tiered_percentage)

    assert_equal integer_results.sort, string_results.sort,
                 'String and integer params should give same results'

    # Test with negative numbers
    negative_results = Project.gteq(-10)
    all_results = Project.all

    assert_equal all_results.count, negative_results.count,
                 'Negative threshold should include all projects'
  end

  test 'time-based scopes work correctly with Time objects' do
    # Test created_since with various Time formats
    time_formats = [
      2.days.ago,
      Time.zone.parse('2023-01-01'),
      Date.yesterday,
      Time.zone.parse('2023-06-01')
    ]

    time_formats.each do |time_format|
      assert_nothing_raised do
        results = Project.created_since(time_format)
        assert_respond_to results, :count, 'Should return a relation'
      end
    end
  end

  test 'scopes maintain proper ActiveRecord::Relation behavior' do
    # Ensure scopes return proper ActiveRecord relations, not arrays
    created_since_relation = Project.created_since(1.day.ago)
    gteq_relation = Project.gteq(50)
    lteq_relation = Project.lteq(150)

    [created_since_relation, gteq_relation, lteq_relation].each do |rel|
      assert_kind_of ActiveRecord::Relation, rel,
                     'Should return ActiveRecord::Relation'
      assert_respond_to rel, :where, 'Should be chainable with scopes'
      assert_respond_to rel, :limit, 'Should be chainable with limit'
      assert_respond_to rel, :order, 'Should be chainable with order'
    end
  end

  test 'badge_percentage_field_name returns correct field for baseline-1' do
    project = projects(:perfect_passing)
    assert_equal :badge_percentage_baseline_1,
                 project.badge_percentage_field_name('baseline-1')
  end

  test 'badge_percentage_field_name returns correct field for baseline-2' do
    project = projects(:perfect_passing)
    assert_equal :badge_percentage_baseline_2,
                 project.badge_percentage_field_name('baseline-2')
  end

  test 'badge_percentage_field_name returns correct field for baseline-3' do
    project = projects(:perfect_passing)
    assert_equal :badge_percentage_baseline_3,
                 project.badge_percentage_field_name('baseline-3')
  end

  test 'badge_percentage_field_name handles unknown level with fallback' do
    project = projects(:perfect_passing)
    # Test the else branch with an unknown level
    assert_equal :badge_percentage_unknown,
                 project.badge_percentage_field_name('unknown')
  end

  test 'baseline_badge_level returns in_progress when no baseline achieved' do
    project = projects(:perfect_passing)
    project.badge_percentage_baseline_1 = 50
    project.badge_percentage_baseline_2 = 0
    project.badge_percentage_baseline_3 = 0
    assert_equal 'in_progress', project.baseline_badge_level
  end

  test 'baseline_badge_level returns baseline-1 when only level 1 achieved' do
    project = projects(:perfect_passing)
    project.badge_percentage_baseline_1 = 100
    project.badge_percentage_baseline_2 = 50
    project.badge_percentage_baseline_3 = 0
    assert_equal 'baseline-1', project.baseline_badge_level
  end

  test 'baseline_badge_level returns baseline-2 when level 2 achieved' do
    project = projects(:perfect_passing)
    project.badge_percentage_baseline_1 = 100
    project.badge_percentage_baseline_2 = 100
    project.badge_percentage_baseline_3 = 50
    assert_equal 'baseline-2', project.baseline_badge_level
  end

  test 'baseline_badge_level returns baseline-3 when level 3 achieved' do
    project = projects(:perfect_passing)
    project.badge_percentage_baseline_1 = 100
    project.badge_percentage_baseline_2 = 100
    project.badge_percentage_baseline_3 = 100
    assert_equal 'baseline-3', project.baseline_badge_level
  end

  test 'baseline_badge_level ignores past achievements if percentage dropped' do
    project = projects(:perfect_passing)
    project.badge_percentage_baseline_1 = 50
    project.badge_percentage_baseline_2 = 0
    project.badge_percentage_baseline_3 = 0
    # Past achievement doesn't count - only current percentage matters
    project.achieved_baseline_1_at = 1.day.ago
    assert_equal 'in_progress', project.baseline_badge_level
  end

  test 'baseline_badge_value returns percentage badge when in_progress' do
    project = projects(:perfect_passing)
    project.badge_percentage_baseline_1 = 42
    project.badge_percentage_baseline_2 = 0
    project.badge_percentage_baseline_3 = 0
    assert_equal 'baseline-pct-42', project.baseline_badge_value
  end

  test 'baseline_badge_value returns level name when achieved' do
    project = projects(:perfect_passing)
    project.badge_percentage_baseline_1 = 100
    project.badge_percentage_baseline_2 = 100
    project.badge_percentage_baseline_3 = 0
    assert_equal 'baseline-2', project.baseline_badge_value
  end

  test 'baseline_badge_value returns highest achieved level' do
    project = projects(:perfect_passing)
    project.badge_percentage_baseline_1 = 100
    project.badge_percentage_baseline_2 = 100
    project.badge_percentage_baseline_3 = 100
    assert_equal 'baseline-3', project.baseline_badge_value
  end

  test 'baseline_badge_src_url returns static URL when recently updated' do
    project = projects(:perfect_passing)
    project.updated_at = 1.hour.ago
    project.badge_percentage_baseline_1 = 42
    assert_equal '/badge_static/baseline-pct-42', project.baseline_badge_src_url
  end

  test 'baseline_badge_src_url returns project URL when not recently updated' do
    project = projects(:perfect_passing)
    project.updated_at = 2.days.ago
    assert_equal "/projects/#{project.id}/baseline", project.baseline_badge_src_url
  end

  test 'compute_baseline_tiered_percentage returns 0-99 when working on baseline-1' do
    project = projects(:perfect_passing)
    project.badge_percentage_baseline_1 = 42
    project.badge_percentage_baseline_2 = 0
    project.badge_percentage_baseline_3 = 0
    assert_equal 42, project.compute_baseline_tiered_percentage
  end

  test 'compute_baseline_tiered_percentage returns 100-199 when baseline-1 complete' do
    project = projects(:perfect_passing)
    project.badge_percentage_baseline_1 = 100
    project.badge_percentage_baseline_2 = 50
    project.badge_percentage_baseline_3 = 0
    assert_equal 150, project.compute_baseline_tiered_percentage
  end

  test 'compute_baseline_tiered_percentage returns 200-299 when baseline-2 complete' do
    project = projects(:perfect_passing)
    project.badge_percentage_baseline_1 = 100
    project.badge_percentage_baseline_2 = 100
    project.badge_percentage_baseline_3 = 75
    assert_equal 275, project.compute_baseline_tiered_percentage
  end

  test 'compute_baseline_tiered_percentage returns 300 when all baseline levels complete' do
    project = projects(:perfect_passing)
    project.badge_percentage_baseline_1 = 100
    project.badge_percentage_baseline_2 = 100
    project.badge_percentage_baseline_3 = 100
    assert_equal 300, project.compute_baseline_tiered_percentage
  end

  test 'compute_baseline_tiered_percentage handles nil values' do
    project = projects(:perfect_passing)
    project.badge_percentage_baseline_1 = nil
    project.badge_percentage_baseline_2 = nil
    project.badge_percentage_baseline_3 = nil
    assert_equal 0, project.compute_baseline_tiered_percentage
  end

  test 'update_baseline_tiered_percentage sets the field correctly' do
    project = projects(:perfect_passing)
    project.badge_percentage_baseline_1 = 100
    project.badge_percentage_baseline_2 = 40
    project.badge_percentage_baseline_3 = 0
    project.update_baseline_tiered_percentage
    assert_equal 140, project.baseline_tiered_percentage
  end

  test 'entry_locale defaults to en' do
    project = @user.projects.build(
      homepage_url: 'https://www.example.org',
      repo_url: 'https://www.example.org/code'
    )
    assert_equal 'en', project.entry_locale
  end

  test 'entry_locale accepts valid locales' do
    @project_built.entry_locale = 'fr'
    assert @project_built.valid?, 'French locale should be valid'
    @project_built.entry_locale = 'zh-CN'
    assert @project_built.valid?, 'Chinese locale should be valid'
    @project_built.entry_locale = 'ja'
    assert @project_built.valid?, 'Japanese locale should be valid'
  end

  test 'entry_locale rejects invalid locales' do
    @project_built.entry_locale = 'xx'
    assert_not @project_built.valid?, 'Invalid locale should be rejected'
    @project_built.entry_locale = ''
    assert @project_built.valid?, 'Empty locale should be accepted (defaults to en)'
    # After validation, blank is normalized to 'en'
    assert_equal 'en', @project_built.entry_locale, 'Empty locale normalized to en'
    @project_built.entry_locale = 'english'
    assert_not @project_built.valid?, 'Full language name should be rejected'
  end

  # rubocop:disable-next Metrics/BlockLength
  test 'check_and_handle_broken_links! respects grace period and marks Unmet on expiry' do
    broken_url = 'https://www.example.org/broken-doc'
    stub_request(:get, 'https://www.example.org').to_return(status: 200)
    stub_request(:get, 'https://www.example.org/').to_return(status: 200)
    stub_request(:get, 'https://www.example.org/code3').to_return(status: 200)
    stub_request(:get, broken_url).to_return(status: 404)

    @project_passing.update!(
      contribution_status: CriterionStatus::MET,
      contribution_justification: "See #{broken_url} for details."
    )
    assert_equal 'passing', @project_passing.badge_level

    day1 = Time.utc(2026, 10, 1, 12, 0, 0)
    emails_before = ActionMailer::Base.deliveries.size
    result1 = @project_passing.check_and_handle_broken_links!(
      checker: LinkChecker.new, grace_days: 14, current_time: day1
    )
    assert_equal({ contribution: broken_url }, result1[:newly_detected])
    assert_empty result1[:expired]
    assert_equal emails_before, ActionMailer::Base.deliveries.size
    pending_notification = JSON.parse(
      @project_passing.reload.pending_broken_link_notifications
    )
    assert_equal({ 'contribution' => broken_url },
                 pending_notification['links'])
    assert_equal 14, pending_notification['grace_days']
    # Still passing during the grace period!
    assert_equal 'passing', @project_passing.badge_level
    assert_includes(
      @project_passing.contribution_justification,
      "(// 🔗💥 Broken link (grace): <#{broken_url}>, " \
      'detected 2026-10-01, fix by 2026-10-15)'
    )

    # After 14 days, the grace period expires and the criterion is marked Unmet
    day15 = Time.utc(2026, 10, 16, 12, 0, 0)
    result2 = @project_passing.check_and_handle_broken_links!(
      checker: LinkChecker.new, grace_days: 14, current_time: day15
    )
    assert_equal({ contribution: broken_url }, result2[:expired])
    @project_passing.reload
    assert_equal CriterionStatus::UNMET, @project_passing.contribution_status
    assert_equal 'in_progress', @project_passing.badge_level
    # The hard-fail marker keeps the grace marker's detected date.
    assert @project_passing.contribution_justification.start_with?(
      '// 🔗💥 Broken link (FAILED): ' \
      "<#{broken_url}>, detected 2026-10-01."
    )
  end

  test 'skipped link checks preserve existing markers' do
    broken_url = 'https://www.example.org/still-broken'
    grace_warning = LinkChecker.format_grace_warning(
      "See #{broken_url}", broken_url, '2026-10-01', 14
    )
    @project_passing.update!(
      homepage_url: broken_url,
      homepage_url_justification:
        LinkChecker.format_broken_prefix('', broken_url, '2026-10-01'),
      contribution_status: CriterionStatus::MET,
      contribution_justification: grace_warning
    )

    checker = LinkChecker.new(max_total_duration: -1)
    assert_empty @project_passing.broken_links(checker)
    result = @project_passing.check_and_handle_broken_links!(
      checker: checker, grace_days: 14, current_time: Time.utc(2026, 10, 20)
    )

    assert_empty result[:recovered]
    @project_passing.reload
    assert_equal(
      LinkChecker.format_broken_prefix('', broken_url, '2026-10-01'),
      @project_passing.homepage_url_justification
    )
    assert_equal grace_warning, @project_passing.contribution_justification
    assert_equal CriterionStatus::MET, @project_passing.contribution_status
  end

  test 'a different broken URL starts a fresh grace period' do
    stub_request(:get, 'https://www.example.org').to_return(status: 200)
    old_url = 'https://www.example.org/old-link'
    new_url = 'https://www.example.org/new-link'
    stub_request(:get, new_url).to_return(status: 404)
    warning = LinkChecker.format_grace_warning(
      "See #{new_url}", old_url, '2026-10-10', 14
    )
    @project_passing.update!(
      contribution_status: CriterionStatus::MET,
      contribution_justification: warning
    )

    result = @project_passing.check_and_handle_broken_links!(
      checker: LinkChecker.new,
      grace_days: 14,
      current_time: Time.utc(2026, 10, 15)
    )

    assert_equal({ contribution: new_url }, result[:newly_detected])
    assert_equal CriterionStatus::MET, @project_passing.reload.contribution_status
    assert_equal(
      LinkChecker.format_grace_warning(
        "See #{new_url}", new_url, '2026-10-15', 14
      ),
      @project_passing.contribution_justification
    )
    notification = JSON.parse(@project_passing.pending_broken_link_notifications)
    assert_equal new_url, notification.dig('links', 'contribution')
  end

  test 'a broken URL replacing an expired one starts a fresh grace period' do
    stub_request(:get, 'https://www.example.org').to_return(status: 200)
    old_url = 'https://www.example.org/expired-link'
    new_url = 'https://www.example.org/replacement-link'
    stub_request(:get, new_url).to_return(status: 404)
    @project_passing.update!(
      contribution_status: CriterionStatus::MET,
      contribution_justification:
        '// 🔗💥 Broken link (FAILED): ' \
        "<#{old_url}>, detected 2026-10-10. See #{new_url}"
    )

    result = @project_passing.check_and_handle_broken_links!(
      checker: LinkChecker.new,
      grace_days: 14,
      current_time: Time.utc(2026, 10, 15)
    )

    assert_equal({ contribution: new_url }, result[:newly_detected])
    assert_equal(
      LinkChecker.format_grace_warning("See #{new_url}", new_url, '2026-10-15', 14),
      @project_passing.reload.contribution_justification
    )
  end

  test 'a grace marker dated in the future restarts the grace period' do
    stub_request(:get, 'https://www.example.org').to_return(status: 200)
    bad_url = 'https://www.example.org/broken-link'
    stub_request(:get, bad_url).to_return(status: 404)
    @project_passing.update!(
      contribution_status: CriterionStatus::MET,
      contribution_justification: LinkChecker.format_grace_warning(
        "See #{bad_url}", bad_url, '2099-01-01', 14
      )
    )

    result = @project_passing.check_and_handle_broken_links!(
      checker: LinkChecker.new,
      grace_days: 14,
      current_time: Time.utc(2026, 10, 15)
    )

    assert_equal({ contribution: bad_url }, result[:newly_detected])
    assert_equal(
      LinkChecker.format_grace_warning("See #{bad_url}", bad_url, '2026-10-15', 14),
      @project_passing.reload.contribution_justification
    )
  end

  test 'link_check_units_for maps changed fields to check units' do
    assert_equal Set.new, Project.link_check_units_for([])
    assert_equal Set.new, Project.link_check_units_for(nil)
    # Saving the homepage re-checks the criterion derived from it.
    assert_equal Set.new(%i[homepage_url sites_https]),
                 Project.link_check_units_for([:homepage_url])
    # repo_url is checked through the repo_public criterion.
    assert_equal Set.new([:repo_public]),
                 Project.link_check_units_for([:repo_url])
    assert_equal Set.new([:contribution]),
                 Project.link_check_units_for([:contribution_justification])
    # String field names work too (params keys can arrive either way).
    assert_equal Set.new([:sites_https]),
                 Project.link_check_units_for(['sites_https_justification'])
    # Fields without URLs map to nothing.
    assert_equal Set.new, Project.link_check_units_for(%i[project_title user_id])
    # Prerequisite criteria are never link-checked.
    assert_equal Set.new,
                 Project.link_check_units_for([:achieve_passing_justification])
    # Mixed changes union together.
    assert_equal Set.new(%i[homepage_url sites_https contribution]),
                 Project.link_check_units_for(%i[homepage_url contribution_justification])
  end

  test 'check_links_after_save! checks only the changed justification' do
    broken_url = 'https://www.example.org/scoped-broken'
    other_url = 'https://www.example.org/scoped-other'
    stub_request(:get, broken_url).to_return(status: 404)

    @project_passing.update!(
      contribution_status: CriterionStatus::MET,
      contribution_justification: "See #{broken_url} for details.",
      interact_status: CriterionStatus::MET,
      interact_justification: "Details at #{other_url}."
    )

    result = @project_passing.check_links_after_save!(
      [:contribution_justification],
      checker: LinkChecker.new(retries: 0)
    )

    assert_equal({ contribution: broken_url }, result[:newly_detected])
    assert_includes @project_passing.reload.contribution_justification,
                    'Broken link (grace)'
    # The untouched criterion was not re-checked or annotated.
    assert_not_requested :get, other_url
    assert_equal CriterionStatus::MET, @project_passing.reload.interact_status
  end

  test 'check_links_after_save! skips fields without URLs' do
    result = @project_passing.check_links_after_save!([:project_title])
    assert_empty result[:newly_detected]
    assert_empty result[:expired]
    assert_empty result[:recovered]
  end

  test 'check_links_after_save! uses the shared status cache' do
    url = 'https://www.example.org/cached-save-check'
    stub_request(:get, url).to_return(status: 200)
    Rails.cache.write(LinkChecker.status_cache_key(url), :ok)
    @project_passing.update!(
      contribution_status: CriterionStatus::MET,
      contribution_justification: "See #{url} for details."
    )

    @project_passing.check_links_after_save!([:contribution_justification])

    # The cached :ok status served the check, so no request was made.
    assert_not_requested :get, url
  end

  # rubocop:disable-next Metrics/BlockLength
  test 'broken-link warning delivery retries after a transient failure' do
    project = projects(:one)
    broken_url = 'https://www.example.org/broken-notification'
    stub_request(:get, broken_url).to_return(status: 404)
    notification = JSON.generate(
      'links' => { 'contribution' => broken_url },
      'grace_days' => 14
    )
    project.update_columns(
      contribution_justification: LinkChecker.format_grace_warning(
        "See #{broken_url}", broken_url, Time.now.utc.to_date.iso8601, 14
      ),
      pending_broken_link_notifications: notification,
      broken_link_notification_send_attempts: 0
    )

    project.user.update_column(:important_notifications, false)
    assert_equal 0, Project.send_broken_link_notifications
    assert_equal notification, project.reload.pending_broken_link_notifications
    project.user.update_column(:important_notifications, true)

    ReportMailer.stub(
      :email_broken_links_owner,
      ->(*) { raise Net::SMTPServerBusy, 'busy' }
    ) do
      assert_equal 0, Project.send_broken_link_notifications
    end
    project.reload
    assert project.pending_broken_link_notifications.present?
    assert_equal 1, project.broken_link_notification_send_attempts

    delivery = Minitest::Mock.new
    delivery.expect :deliver_now!, nil
    ReportMailer.stub(
      :email_broken_links_owner, ->(*) { delivery }
    ) do
      assert_equal 1, Project.send_broken_link_notifications
    end
    delivery.verify
    project.reload
    assert_equal '', project.pending_broken_link_notifications
    assert_equal 0, project.broken_link_notification_send_attempts

    project.update_columns(
      pending_broken_link_notifications: notification,
      broken_link_notification_send_attempts:
        Project::MAX_NOTIFICATION_ATTEMPTS - 1
    )
    ReportMailer.stub(
      :email_broken_links_owner,
      ->(*) { raise Net::SMTPServerBusy, 'busy' }
    ) do
      assert_equal 0, Project.send_broken_link_notifications
    end
    project.reload
    assert_equal '', project.pending_broken_link_notifications
    assert_equal Project::MAX_NOTIFICATION_ATTEMPTS,
                 project.broken_link_notification_send_attempts
  end

  # rubocop:disable-next Metrics/BlockLength
  test 'broken-link warnings are discarded after recovery or grace expiry' do
    project = projects(:one)
    broken_url = 'https://www.example.org/recovered-notification'
    notification = JSON.generate(
      'links' => { 'contribution' => broken_url }, 'grace_days' => 14
    )
    project.user.update_column(:important_notifications, true)
    project.update_columns(
      contribution_justification: LinkChecker.format_grace_warning(
        "See #{broken_url}", broken_url, Time.now.utc.to_date.iso8601, 14
      ),
      pending_broken_link_notifications: notification,
      broken_link_notification_send_attempts: 0
    )
    stub_request(:get, broken_url).to_return(status: 200)
    ReportMailer.stub(
      :email_broken_links_owner, ->(*) { flunk 'recovered link was emailed' }
    ) do
      assert_equal 0, Project.send_broken_link_notifications
    end
    assert_equal '', project.reload.pending_broken_link_notifications

    active_url = 'https://www.example.org/active-notification'
    mixed_notification = JSON.generate(
      'links' => {
        'contribution' => broken_url, 'sites_https' => active_url
      },
      'grace_days' => 14
    )
    project.update_columns(
      contribution_justification: LinkChecker.format_grace_warning(
        "See #{broken_url}", broken_url, Time.now.utc.to_date.iso8601, 14
      ),
      sites_https_justification: LinkChecker.format_grace_warning(
        "See #{active_url}", active_url, Time.now.utc.to_date.iso8601, 14
      ),
      pending_broken_link_notifications: mixed_notification,
      broken_link_notification_send_attempts: 0
    )
    stub_request(:get, broken_url).to_return(status: 200)
    stub_request(:get, active_url).to_return(status: 404)
    ReportMailer.stub(
      :email_broken_links_owner, ->(*) { raise Net::SMTPServerBusy, 'busy' }
    ) do
      assert_equal 0, Project.send_broken_link_notifications
    end
    project.reload
    assert_equal(
      { 'sites_https' => active_url },
      JSON.parse(project.pending_broken_link_notifications)['links']
    )
    assert_equal 1, project.broken_link_notification_send_attempts

    expired_date = (Time.now.utc.to_date - 14).iso8601
    project.update_columns(
      contribution_justification: LinkChecker.format_grace_warning(
        "See #{broken_url}", broken_url, expired_date, 14
      ),
      pending_broken_link_notifications: notification,
      broken_link_notification_send_attempts: 0
    )
    checker = Minitest::Mock.new
    ReportMailer.stub(
      :email_broken_links_owner, ->(*) { flunk 'expired link was emailed' }
    ) do
      assert_equal 0, Project.send_broken_link_notifications(checker: checker)
    end
    checker.verify
    assert_equal '', project.reload.pending_broken_link_notifications
  end

  test 'a failed metal loss email does not prevent recording a successful baseline email' do
    project = projects(:one)
    project.user.update_column(:important_notifications, true)
    project.update_columns(
      tiered_percentage: 0, baseline_tiered_percentage: 0,
      unreported_badge_loss: 1, unreported_baseline_badge_loss: 1,
      loss_send_attempts: 0
    )
    delivery = Minitest::Mock.new
    delivery.expect :deliver_now!, nil
    mailer =
      lambda do |_project, _user, _old, _new, _lost, suffix|
        raise Net::SMTPServerBusy, 'busy' if suffix == 'badge'

        delivery
      end
    ReportMailer.stub(:email_owner_with_user, mailer) do
      assert_equal 1, Project.send_loss_notifications
    end
    delivery.verify
    project.reload
    assert_equal 1, project.unreported_badge_loss
    assert_equal 0, project.unreported_baseline_badge_loss
    assert_equal 1, project.loss_send_attempts
  end

  test 'obsolete queued criterion names are discarded without sending' do
    project = projects(:one)
    project.user.update_column(:important_notifications, true)
    project.update_columns(
      pending_broken_link_notifications: JSON.generate(
        'links' => { 'retired_criterion' => 'https://www.example.org/retired' },
        'grace_days' => 14
      )
    )

    assert_no_difference('ActionMailer::Base.deliveries.size') do
      assert_equal 0, Project.send_broken_link_notifications
    end
    assert_equal '', project.reload.pending_broken_link_notifications
  end

  test 'pending base URL warnings are checked against the current homepage and repository' do
    project = projects(:one)
    project.user.update_column(:important_notifications, true)
    homepage = 'https://www.example.org/broken-home'
    repository = 'https://www.example.org/broken-repo'
    date = Time.now.utc.to_date.iso8601
    links = { 'homepage_url' => homepage, 'repo_public' => repository }
    project.update_columns(
      homepage_url: homepage, repo_url: repository,
      homepage_url_justification: LinkChecker.format_grace_warning('', homepage, date, 14),
      repo_public_justification: LinkChecker.format_grace_warning('', repository, date, 14),
      pending_broken_link_notifications: JSON.generate('links' => links, 'grace_days' => 14)
    )
    stub_request(:get, homepage).to_return(status: 404)
    stub_request(:get, repository).to_return(status: 404)

    assert_difference('ActionMailer::Base.deliveries.size', 1) do
      assert_equal 1, Project.send_broken_link_notifications
    end
    assert_equal '', project.reload.pending_broken_link_notifications
    assert_includes ActionMailer::Base.deliveries.last.body.encoded, homepage
    assert_includes ActionMailer::Base.deliveries.last.body.encoded, repository
  end

  test 'broken-link warnings send only the remaining grace period' do
    project = projects(:one)
    broken_url = 'https://www.example.org/remaining-grace'
    detected_date = (Time.now.utc.to_date - 3).iso8601
    notification = JSON.generate(
      'links' => { 'contribution' => broken_url }, 'grace_days' => 14
    )
    project.user.update_column(:important_notifications, true)
    project.update_columns(
      contribution_justification: LinkChecker.format_grace_warning(
        "See #{broken_url}", broken_url, detected_date, 14
      ),
      pending_broken_link_notifications: notification,
      broken_link_notification_send_attempts: 0
    )
    stub_request(:get, broken_url).to_return(status: 404)
    delivery = Minitest::Mock.new
    delivery.expect :deliver_now!, nil
    ReportMailer.stub(
      :email_broken_links_owner,
      lambda do |_project, _links, grace_days|
        assert_equal 11, grace_days
        delivery
      end
    ) do
      assert_equal 1, Project.send_broken_link_notifications
    end
    delivery.verify
  end

  test 'skipped checks leave pending broken-link warnings queued' do
    project = projects(:one)
    broken_url = 'https://www.example.org/skipped-notification'
    notification = JSON.generate(
      'links' => { 'contribution' => broken_url }, 'grace_days' => 14
    )
    project.user.update_column(:important_notifications, true)
    project.update_columns(
      contribution_justification: LinkChecker.format_grace_warning(
        "See #{broken_url}", broken_url, Time.now.utc.to_date.iso8601, 14
      ),
      pending_broken_link_notifications: notification,
      broken_link_notification_send_attempts: 0
    )
    ReportMailer.stub(
      :email_broken_links_owner, ->(*) { flunk 'skipped link was emailed' }
    ) do
      assert_equal(
        0,
        Project.send_broken_link_notifications(
          checker: LinkChecker.new(max_total_duration: -1)
        )
      )
    end
    assert_equal notification, project.reload.pending_broken_link_notifications
  end

  # rubocop:disable-next Metrics/BlockLength
  test 'new broken-link warnings queued during delivery are not acknowledged' do
    project = projects(:one)
    first_url = 'https://www.example.org/first-pending'
    second_url = 'https://www.example.org/second-pending'
    notification = JSON.generate(
      'links' => { 'contribution' => first_url }, 'grace_days' => 14
    )
    project.user.update_column(:important_notifications, true)
    project.update_columns(
      contribution_justification: LinkChecker.format_grace_warning(
        "See #{first_url}", first_url, Time.now.utc.to_date.iso8601, 14
      ),
      sites_https_justification: LinkChecker.format_grace_warning(
        "See #{second_url}", second_url, Time.now.utc.to_date.iso8601, 14
      ),
      pending_broken_link_notifications: notification,
      broken_link_notification_send_attempts: 0
    )
    stub_request(:get, first_url).to_return(status: 404)
    stub_request(:get, second_url).to_return(status: 404)
    delivery = Minitest::Mock.new
    delivery.expect :deliver_now!, nil
    ReportMailer.stub(
      :email_broken_links_owner,
      lambda do |*|
        project.reload.queue_new_broken_link_notification(
          { sites_https: second_url }
        )
        delivery
      end
    ) do
      assert_equal 1, Project.send_broken_link_notifications
    end
    delivery.verify
    pending = JSON.parse(project.reload.pending_broken_link_notifications)
    assert_equal(
      {
        'contribution' => first_url,
        'sites_https' => second_url
      },
      pending['links']
    )
  end

  # rubocop:disable-next Metrics/BlockLength
  test 'batch link checking uses a finite checker for each project' do
    project = Project.reorder(
      Arel.sql(
        'last_link_check_at ASC NULLS FIRST, tiered_percentage DESC, ' \
        'updated_at ASC, id ASC'
      )
    ).first
    broken_url = 'https://www.example.org/skipped-batch-link'
    warning = LinkChecker.format_grace_warning(
      "See #{broken_url}", broken_url, Time.now.utc.to_date.iso8601, 14
    )
    project.update_columns(
      contribution_justification: warning,
      contribution_status: CriterionStatus::MET,
      pending_broken_link_notifications: ''
    )
    expired_checker = LinkChecker.new(max_total_duration: -1)
    calls = 0
    factory =
      lambda do |**options|
        assert_equal Project::LINK_CHECK_MAX_DURATION,
                     options[:max_total_duration]
        assert_instance_of Hash, options[:cache]
        calls += 1
        expired_checker
      end

    LinkChecker.stub(:new, factory) do
      Project.check_projects_links(limit: 1)
    end

    assert_equal 1, calls
    project.reload
    assert_equal warning, project.contribution_justification
    assert_not_nil project.last_link_check_at
  end

  # rubocop:disable-next Metrics/BlockLength
  test 'broken_links, recovery during grace period, and check_projects_links batch reporting' do
    broken_url = 'https://www.example.org/broken-doc'
    stub_request(:get, 'https://www.example.org').to_return(status: 404)
    stub_request(:get, 'https://www.example.org/code3').to_return(status: 404)
    stub_request(:get, broken_url).to_return(status: 404)

    @project_passing.update!(
      homepage_url: 'https://www.example.org',
      repo_url: 'https://www.example.org/code3',
      contribution_status: CriterionStatus::MET,
      contribution_justification: "See #{broken_url} for details."
    )

    broken = @project_passing.broken_links(LinkChecker.new)
    assert_equal ['https://www.example.org'], broken[:homepage_url]
    assert_equal ['https://www.example.org/code3'], broken[:repo_url]
    assert_equal [broken_url], broken[:contribution]

    affected_ids = Project.check_projects_links(
      limit: 5, grace_days: 14, checker: LinkChecker.new
    )
    assert_includes affected_ids, @project_passing.id

    assert_nil ReportMailer.report_broken_links_summary([]).message.to

    # When the links recover during the grace period, the warning markers are stripped
    stub_request(:get, 'https://www.example.org').to_return(status: 200)
    stub_request(:get, 'https://www.example.org/code3').to_return(status: 200)
    stub_request(:get, broken_url).to_return(status: 200)

    recovered = @project_passing.reload.check_and_handle_broken_links!(
      checker: LinkChecker.new, grace_days: 14
    )
    assert_includes recovered[:recovered], :contribution
    assert_equal "See #{broken_url} for details.",
                 @project_passing.reload.contribution_justification
  end

  # rubocop:disable-next Metrics/BlockLength
  test 'link checks advance ordering, preserve near-limit justifications, and notify baseline loss' do
    broken_url = 'https://www.example.org/broken-max'
    good_doc = 'https://www.example.org/good-doc'
    stub_request(:get, 'https://www.example.org').to_return(status: 404)
    stub_request(:get, 'https://www.example.org/code3').to_return(status: 200)
    stub_request(:get, broken_url).to_return(status: 404)
    stub_request(:get, good_doc).to_return(status: 200)

    padding = 'a' * (Project::MAX_TEXT_LENGTH - broken_url.length - 1)
    near_limit_just = "#{padding} #{broken_url}"
    assert_equal Project::MAX_TEXT_LENGTH, near_limit_just.length

    @project_passing.update!(
      homepage_url: 'https://www.example.org',
      sites_https_status: CriterionStatus::MET,
      sites_https_justification: "Docs at #{good_doc}",
      contribution_status: CriterionStatus::MET,
      contribution_justification: near_limit_just
    )

    # First check detects broken homepage_url + contribution without failing MAX_TEXT_LENGTH
    day1 = Time.utc(2026, 10, 1, 12, 0, 0)
    @project_passing.check_and_handle_broken_links!(
      checker: LinkChecker.new, grace_days: 14, current_time: day1
    )
    @project_passing.reload
    assert_equal day1, @project_passing.last_link_check_at
    assert_operator @project_passing.contribution_justification.length, :>, Project::MAX_TEXT_LENGTH
    assert_not_nil CriterionFieldValidator.validate_justification(
      @project_passing.contribution_justification
    )
    assert_nil CriterionFieldValidator.validate_justification('x' * (Project::MAX_TEXT_LENGTH + 1))

    # User justification whose stripped length exceeds MAX_TEXT_LENGTH is still rejected
    @project_passing.contribution_justification = 'x' * (Project::MAX_TEXT_LENGTH + 1)
    assert_not @project_passing.valid?
    @project_passing.reload

    @project_passing.contribution_justification = "a#{' ' * Project::MAX_TEXT_LENGTH}"
    assert_not @project_passing.valid?
    @project_passing.reload

    # Second check during grace period does not reset sites_https warning despite good_doc
    day5 = Time.utc(2026, 10, 5, 12, 0, 0)
    mid_res = @project_passing.check_and_handle_broken_links!(
      checker: LinkChecker.new, grace_days: 14, current_time: day5
    )
    assert_empty mid_res[:recovered]
    assert_equal day5, @project_passing.reload.last_link_check_at

    # Baseline-1 project with owner opting out of important_notifications
    Criteria['baseline-1'].each_key do |crit|
      @project_passing[:"#{crit}_status"] = CriterionStatus::MET
    end
    @project_passing.osps_vm_02_01_justification = "Policy at #{broken_url}"
    @project_passing.save!
    assert_equal 'baseline-1', @project_passing.baseline_badge_level

    owner = User.find(@project_passing.user_id)
    owner.update!(important_notifications: false)

    ActionMailer::Base.deliveries.clear
    day20 = Time.utc(2026, 10, 20, 12, 0, 0)
    exp_res = @project_passing.check_and_handle_broken_links!(
      checker: LinkChecker.new, grace_days: 0, current_time: day20
    )
    assert_includes exp_res[:expired].keys, :sites_https
    assert_includes exp_res[:expired].keys, :osps_vm_02_01
    assert_equal 'in_progress', @project_passing.reload.baseline_badge_level
    assert_operator @project_passing.unreported_baseline_badge_loss, :>, 0
    assert(ActionMailer::Base.deliveries.none? { |m| m.to.include?(owner.email) })

    owner.update!(important_notifications: true)
    ReportMailer.stub(
      :email_owner_with_user, ->(*) { raise Net::SMTPServerBusy, 'busy' }
    ) do
      assert_equal 0, Project.send_loss_notifications
    end
    assert_equal 1, @project_passing.reload.loss_send_attempts

    delivery = Minitest::Mock.new
    2.times { delivery.expect :deliver_now!, nil }
    ReportMailer.stub(:email_owner_with_user, ->(*) { delivery }) do
      assert_equal 2, Project.send_loss_notifications
    end
    delivery.verify
    assert_equal 0, @project_passing.reload.unreported_badge_loss
    assert_equal 0, @project_passing.unreported_baseline_badge_loss
  end

  test 'github_path accepts only GitHub repo URLs' do
    assert_equal 'asdf/1234', Project.github_path('https://github.com/asdf/1234/')
    assert_equal 'asdf-123_/1234as-',
                 Project.github_path('https://github.com/asdf-123_/1234as-/')
    assert_equal 'asdf/1234', Project.github_path('https://github.com/asdf/1234.git')
    [
      nil, '',
      'https://github.com/asdf123_/1234%20as-/',
      'https://github.com/asdf%20123_/1234as-/',
      'https://github.com/asdf123_/1234 as-/',
      'https://github.com/asdf 123_/1234as-/',
      'https://github.com.more/asdf-123_/1234as-/',
      'https://my.github.com/asdf-123_/1234as-/',
      'http://github.com/asdf/1234/',
      'https://github.com/asdf/1234-/s',
      'https://github.com/asdf/1234/?',
      'https://githubs.com/asdf/1234/',
      'https://githubxcom/asdf/1234/',
      "https://github.com/asdf/1234/\n"
    ].each { |url| assert_nil Project.github_path(url), url }
  end

  test 'fill_github_account_ids fills only empty IDs unless given a project' do
    Project.update_all(repo_url: nil)
    empty, known, gone = projects(:one, :two, :perfect).map(&:reload)
    empty.update_columns(repo_url: 'http://github.com/alice/empty')
    known.update_columns(repo_url: 'https://github.com/alice/known',
                         repo_github_account_id: 111)
    gone.update_columns(repo_url: 'https://github.com/alice/gone')
    { 'empty' => 200, 'known' => 200, 'gone' => 404 }.each do |name, status|
      stub_github_repo_api("alice/#{name}", account_id: 222, status: status)
    end

    before = empty.slice(:updated_at, :lock_version)
    Project.fill_github_account_ids(pause: 0)
    assert_equal 222, empty.reload.repo_github_account_id
    # Bookkeeping isn't a user change, and mustn't break an open edit form
    assert_equal before, empty.slice(:updated_at, :lock_version)
    assert_equal 111, known.reload.repo_github_account_id
    assert_equal 0, gone.reload.repo_github_account_id # No such repo
    assert_empty Project.lacking_github_account_id # So we won't ask again

    Project.fill_github_account_ids(id: known.id, pause: 0) do |project, new_id|
      assert_equal [known.id, 111, 222], [project.id, project.repo_github_account_id, new_id]
      # Projects have hundreds of columns; load only the few we need.
      assert_equal %w[id repo_url repo_github_account_id], project.attributes.keys
    end
    assert_equal 222, known.reload.repo_github_account_id

    # If GitHub doesn't know the repo, keep an old real ID.
    gone.update_columns(repo_github_account_id: 111)
    Project.fill_github_account_ids(id: gone.id, pause: 0)
    assert_equal 111, gone.reload.repo_github_account_id

    # If GitHub doesn't answer, keep the old ID.
    stub_github_repo_api('alice/known', status: 503)
    Project.fill_github_account_ids(id: known.id, pause: 0)
    assert_equal 222, known.reload.repo_github_account_id
  end
end
