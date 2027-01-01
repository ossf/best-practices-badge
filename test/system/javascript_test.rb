# frozen_string_literal: true

# Copyright 2015-2017, the Linux Foundation, IDA, and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'application_system_test_case'

# rubocop:disable-next Metrics/ClassLength
class JavascriptTest < ApplicationSystemTestCase
  CHECK = /result_symbol_check/
  QUESTION = /result_symbol_question/

  setup do
    @project_passing = projects(:perfect_passing)
    @user = users(:test_user)
    @project = projects(:one)
  end

  test 'Check show/hide Met on show for passing' do
    visit project_path(@project_passing, locale: :en)
    wait_for_page_load
    find('#toggle-expand-all-panels').click
    wait_for_jquery
    assert_selector(:css, '#discussion')
    assert_selector(:css, '#english')
    assert_selector(:css, '#contribution')
    assert_selector(:css, '#repo_public')
    assert_selector(:css, '#report_process')
    find('#toggle-hide-metna-criteria').click
    wait_for_jquery
    refute_selector(:css, '#discussion')
    refute_selector(:css, '#english')
    refute_selector(:css, '#contribution')
    refute_selector(:css, '#repo_public')
    refute_selector(:css, '#report_process')
  end

  test 'Check show/hide Met works for silver' do
    visit project_section_path(@project_passing, 'silver', locale: :en)
    wait_for_page_load
    find('#toggle-expand-all-panels').click
    wait_for_jquery
    assert_selector(:css, '#contribution_requirements')
    assert_selector(:css, '#report_tracker')
    assert_selector(:css, '#warnings_strict')
    find('#toggle-hide-metna-criteria').click
    wait_for_jquery
    refute_selector(:css, '#contribution_requirements')
    refute_selector(:css, '#report_tracker')
    refute_selector(:css, '#warnings_strict')
  end

  # JavaScript to get an element's top relative to our fixed header's bottom,
  # and whether we can see the element's text. We can if the middle of its
  # first visible text is on the screen with nothing (e.g., our header) over it.
  ANCHORED_TEXT_STATE = <<~JAVASCRIPT
    (function(target) {
      var header = $('.navbar-fixed-top')[0].getBoundingClientRect();
      var walker = document.createTreeWalker(target, NodeFilter.SHOW_TEXT);
      var range = document.createRange();
      var box = { width: 0 };
      while (!box.width && walker.nextNode()) {
        if (walker.currentNode.data.trim()) {
          range.selectNodeContents(walker.currentNode);
          box = range.getClientRects()[0] || box;
        }
      }
      var shown = document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2);
      return [target.getBoundingClientRect().top - header.bottom, !!shown && target.contains(shown)];
    })(this)
  JAVASCRIPT

  # Wait until we've scrolled to the element (so its top is just below our
  # header) and can see its text.
  def assert_scrolled_to(id)
    assert_selector(:css, "##{id}") do |target|
      distance, text_visible = target.evaluate_script(ANCHORED_TEXT_STATE)
      distance.between?(-2, 20) && text_visible
    end
  end

  test 'The header does not cover what an anchor names' do
    # A panel's heading, and a criterion inside a panel that starts closed
    %w[reporting build].each do |id|
      visit 'about:blank' # Else we'd only change the anchor, not load the page
      visit project_section_path(@project, 'passing', locale: :en, anchor: id)
      wait_for_page_load
      assert_scrolled_to id

      # Going to the same URL again is what pressing Enter in the URL bar does.
      # We can't type there, because it isn't part of the page.
      # Do it again with a taller header, since its height can change.
      [0, 150].each do |extra_height| # rubocop:disable Performance/CollectionLiteralInLoop
        execute_script("$('.navbar-fixed-top').css('padding-bottom', #{extra_height}); window.scrollTo(0, 0);")
        # Wait until the browser has shown this, as it would have for a person
        evaluate_async_script(
          'var done = arguments[0]; requestAnimationFrame(function() { requestAnimationFrame(done); });'
        )
        assert_equal 0, evaluate_script('window.scrollY')
        execute_script('location.assign(location.href)')
        assert_scrolled_to id
      end
    end
  end

  test 'Returning to the window does not scroll' do
    visit project_section_path(@project, 'passing', locale: :en, anchor: 'build')
    wait_for_page_load
    assert_scrolled_to 'build'

    execute_script('window.scrollTo(0, 0)')
    execute_script("window.dispatchEvent(new Event('focus'))")
    # A scroll would come after a 10 ms timer and an animation frame.
    scrolled_to =
      evaluate_async_script('var done = arguments[0]; setTimeout(function() { done(window.scrollY); }, 300);')
    assert_equal 0, scrolled_to
  end

  test 'Warnings update live while editing' do
    # Skip callbacks; we only need this answer to be in the database.
    @project.update_columns(
      installation_common_status: CriterionStatus::NA,
      installation_common_justification: '// All of this is ignored'
    )
    visit login_path(locale: :en)
    fill_in 'Email', with: @user.email
    fill_in 'Password', with: 'password'
    click_button 'Log in using custom account'
    assert_text 'Logged in!'

    visit "/en/projects/#{@project.id}/silver/edit"
    wait_for_page_load
    kill_sticky_headers
    find('#toggle-expand-all-panels').click
    wait_for_jquery

    # Empty warnings aren't displayed, so assert_no_selector means "no warning".
    needs_text = I18n.t('projects.misc.justification_required_warning')
    assert_selector '#installation_common_warning', text: needs_text
    fill_in 'project_installation_common_justification', with: 'A real reason'
    assert_no_selector '#installation_common_warning'
    fill_in 'project_installation_common_justification', with: '// A comment'
    assert_selector '#installation_common_warning', text: needs_text

    assert_no_selector '#governance_warning'
    ensure_choice 'project_governance_status_met'
    assert_selector '#governance_warning',
                    text: I18n.t('projects.misc.url_required_warning')
    fill_in 'project_governance_justification', with: 'https://example.com/g'
    assert_no_selector '#governance_warning'
  end

  test 'Can edit baseline-1 form with JavaScript updates' do
    # Log in as test_user who owns the project
    visit projects_path(locale: :en)
    click_on 'Login'
    fill_in 'Email', with: @user.email
    fill_in 'Password', with: 'password'
    click_button 'Log in using custom account'
    assert_text 'Logged in!'

    # Visit the baseline-1 edit page directly
    visit "/en/projects/#{@project.id}/baseline-1/edit"
    wait_for_page_load

    # Expand all panels to ensure proper initialization
    find('#toggle-expand-all-panels').click
    # Wait for jQuery to finish, which includes panel expansion animations
    wait_for_jquery

    # Wait for the radio button to be present, visible, and interactable
    # Use a more robust wait that ensures the element is truly ready
    assert_selector '#project_osps_ac_01_01_status_met', visible: true, wait: 10

    # Get initial panel count - automation may fill some criteria on first edit
    initial_panel_text = find('#controls .satisfaction-text').text
    # Extract the number filled (e.g., "4/24" -> 4)
    initial_filled = initial_panel_text.match(%r{^(\d+)/\d+$})[1].to_i

    # Get initial progress bar percentage
    initial_progress = find('.badge-progress').text

    # Find the first baseline criterion (osps_ac_01_01) and verify it starts
    # with question mark icon (automation doesn't fill osps_ac_01_01)
    first_criterion_icon = find('#osps_ac_01_01_enough')
    assert_match QUESTION, first_criterion_icon['src'],
                 'Criterion should start with question mark icon'

    # Click the "Met" radio button for the first baseline criterion
    # Use ensure_choice to handle potential flaky clicks
    ensure_choice 'project_osps_ac_01_01_status_met'
    wait_for_jquery

    # Verify the criterion result icon changed to check mark
    first_criterion_icon = find('#osps_ac_01_01_enough')
    assert_match CHECK, first_criterion_icon['src'],
                 'Criterion icon should change to check mark'

    # Verify panel count increased by 1
    new_panel_text = find('#controls .satisfaction-text').text
    new_filled = new_panel_text.match(%r{^(\d+)/\d+$})[1].to_i
    assert_equal initial_filled + 1, new_filled,
                 'Panel count should have increased by 1'

    # Verify progress bar increased from initial value
    new_progress = find('.badge-progress').text
    assert_not_equal initial_progress, new_progress,
                     "Progress bar should have increased from #{initial_progress}"
    assert_match(/^\d+%$/, new_progress,
                 'Progress bar should be a percentage')
  end
end
