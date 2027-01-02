# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

# Broken-link checking for Project: which URLs matter, applying check
# results to pending_findings, the daily batch, the check after a save, and
# the owner's warning email. docs/broken_link_checking_plan.md is the
# design and explains the why; LinkFailureState has the per-URL rules.
# rubocop:disable-next Metrics/ModuleLength
module ProjectLinkChecking
  extend ActiveSupport::Concern

  using SymbolRefinements

  BASE_URL_FIELDS = %i[homepage_url repo_url].freeze

  # Criteria that summarize other criteria; we don't check their links.
  PREREQUISITE_CRITERIA = %i[achieve_passing achieve_silver].freeze
  LINK_CRITERIA = (Criteria.all - PREREQUISITE_CRITERIA).freeze
  LINK_FIELDS = (BASE_URL_FIELDS + LINK_CRITERIA.map(&:justification)).freeze
  # Level's internal name (e.g., "0") => the LINK_FIELDS on its form
  FORM_LINK_FIELDS =
    Criteria.keys.index_with do |level|
      (BASE_URL_FIELDS + (Criteria[level].keys.map(&:justification) & LINK_FIELDS)).freeze
    end.freeze
  # Field => the member of LINK_FIELDS to check if that field changes. A
  # criterion's status and justification both lead to its justification.
  AFFECTED_LINK_FIELD =
    BASE_URL_FIELDS.index_with(&:itself).merge(
      *LINK_CRITERIA.map { |name| { name.status => name.justification, name.justification => name.justification } }
    ).freeze
  IN_USE_STATUSES = [CriterionStatus::MET, CriterionStatus::NA].freeze

  # PaperTrail's whodunnit for our automated edits. No user has this ID
  # (PostgreSQL IDs start at 1), and it keeps whodunnit a numeric string.
  SYSTEM_USER_ID = 0

  # Off by default, because this can take away badges, and links often
  # break as projects age. Before turning it on, or raising the limit a
  # lot, estimate how many badges would be lost. See the plan's "Rollout".
  MAX_LINK_CHECKS = (ENV['BADGEAPP_MAX_LINK_CHECKS'] || 0).to_i
  MAX_LINK_RECHECKS = (ENV['BADGEAPP_MAX_LINK_RECHECKS'] || 20).to_i
  MAX_BROKEN_LINK_NOTIFICATIONS =
    (ENV['BADGEAPP_MAX_BROKEN_LINK_NOTIFICATIONS'] || 10).to_i
  LINK_ABORT_MIN_URLS = (ENV['BADGEAPP_LINK_ABORT_MIN_URLS'] || 20).to_i
  LINK_ABORT_PERCENT = (ENV['BADGEAPP_LINK_ABORT_PERCENT'] || 50).to_i

  # Seconds to spend checking one project's URLs (or one warning's). It must
  # be well over the time for one site that never answers, which is
  # LinkChecker's DEFAULT_TIMEOUT for each of its tries. Otherwise
  # we'd never conclude that such a site's links, or any after them, are broken.
  LINK_CHECK_MAX_DURATION = 90
  # The check after a save must keep saves fast: one short try per URL.
  LINK_CHECK_SAVE_TIMEOUT = 3
  LINK_CHECK_SAVE_MAX_DURATION = 10

  # If true, a broken link can change an answer only if the criterion
  # requires a URL. It's normally off because readers, human and AI, need
  # working links to the evidence even when we don't require one.
  BROKEN_LINK_ONLY_IF_URL_REQUIRED =
    ENV['BADGEAPP_BROKEN_LINK_ONLY_IF_URL_REQUIRED'] == 'true'

  # What follows a URL if it's really the start of a longer one
  LONGER_URL = %r{\A(?:[\w/?#&=%~+-]|[.,:;!]\w)}

  # What replace_links! accepts as a new URL. We leave out characters that
  # are legal in URLs but mean something in Markdown.
  REPLACEMENT_URL =
    %r{\Ahttps?://[A-Za-z0-9.-]+(?::\d+)?(?:/[-\w.~/%+@!,:;=&?\#]*)?\z}

  # Known-good URLs on unrelated infrastructure. If either fails, our own
  # network is probably the problem, so the batch changes nothing.
  LINK_CANARY_URLS = %w[
    https://github.com/ossf/best-practices-badge https://www.google.com/
  ].freeze

  # The rotation's order: least recently checked, then the higher of the
  # metal and baseline levels (gold with baseline-3, and so on), then least
  # recently edited. Dividing by 100 gives the level (see the columns'
  # comments), so progress within a level doesn't matter.
  # Migration 20261229000000 indexes exactly this (PostgreSQL-specific; see
  # docs/design.md), so change both together.
  LINK_CHECK_ORDER =
    'last_link_check_at ASC NULLS FIRST, ' \
    '(GREATEST(tiered_percentage, baseline_tiered_percentage) / 100) DESC, ' \
    'updated_at ASC, id ASC'

  # What send_broken_link_warning and NOTIFICATION_SERIES need; see the
  # warning on LOSS_NOTIFY_PROJECT_FIELDS before trimming it.
  BROKEN_LINK_NOTIFY_PROJECT_FIELDS =
    'id, user_id, name, pending_findings, unreported_broken_link_warning, ' \
    'broken_link_notification_send_attempts'

  # @return [Hash{String=>String}] normalized URL => URL as written
  def urls_in_field(field)
    if BASE_URL_FIELDS.include?(field)
      { LinkChecker.normalize_url(self[field]) => self[field] }.except(nil)
    else
      LinkChecker.urls_in_justification(self[field])
    end
  end

  # @return [Hash{String=>Symbol}] normalized URL => base URL field
  def base_link_urls
    BASE_URL_FIELDS.each_with_object({}) do |field, urls|
      urls_in_field(field).each_key { |url| urls[url] ||= field }
    end
  end

  # Every URL in these fields and all of those fields it's in.
  # @param fields [Array<Symbol>] members of LINK_FIELDS
  # @return [Hash{String=>Hash}] normalized URL => {field => URL as written}
  def link_locations(fields = LINK_FIELDS)
    fields.each_with_object({}) do |field, locations|
      urls_in_field(field).each { |url, written| (locations[url] ||= {})[field] = written }
    end
  end

  # The URLs whose failure would matter now; see the plan's "URLs in use".
  # @return [Set<String>] normalized URLs
  def link_urls_in_use
    urls = base_link_urls.keys
    LINK_CRITERIA.each do |criterion|
      next if IN_USE_STATUSES.exclude?(self[criterion.status])

      urls.concat(urls_in_field(criterion.justification).keys)
    end
    urls.to_set
  end

  # @param field [Symbol] :homepage_url or :repo_url
  # @return [Date, nil] when the field's URL first failed, if it's Final
  #   (the form shows a note next to it)
  def broken_base_url_since(field)
    entry = LinkFailureState.parse(pending_findings)[LinkChecker.normalize_url(self[field])]
    entry[:first_failed_on] if entry&.dig(:final_on)
  end

  # Apply check results under a row lock, on freshly reloaded data (the
  # owner may have edited the project meanwhile), so concurrent writers
  # can't undo each other. See the plan's "Data" and "Entering Final".
  # @param results [Hash{String=>Symbol}] normalized URL => :ok, :fail,
  #   or :inconclusive
  # @param today [Date]
  # @param rotation [Boolean] true for the batch's whole-project check
  # @return [Hash{Symbol=>Hash}] :confirmed and :final, each mapping a
  #   URL to its base URL field (nil if it isn't one)
  # rubocop:disable-next Metrics/MethodLength, Metrics/AbcSize
  def apply_link_results(results, today: Time.now.utc.to_date, rotation: false)
    events = { confirmed: {}, final: {} }
    edited = false
    old_levels = nil
    purge =
      with_lock do
        old_levels = [badge_level, baseline_badge_level]
        old_entries = LinkFailureState.parse(pending_findings)
        in_use = link_urls_in_use
        base = base_link_urls
        entries = old_entries.slice(*in_use)
        results.slice(*in_use).each do |url, result|
          old = entries[url]
          entry, event = LinkFailureState.transition(
            old, result, today, base_url: base.key?(url)
          )
          entry ? entries[url] = entry : entries.delete(url)
          next if event == :none

          events[event][url] = base[url]
          edited |= mark_broken_link(url, old[:first_failed_on]) if event == :final
        end
        entries.reject! { |_url, entry| LinkFailureState.expired?(entry, today) }
        write_link_failures(entries, edited, events[:confirmed].any?, rotation, old_levels)
        events[:final].any? || final_urls(old_entries) != final_urls(entries)
      end
    self.class.__send__(:purge_project_cdn_data, self) if purge
    notify_if_levels_changed(*old_levels) if edited
    events
  end

  # The fields whose links to check after a save, those it affected first.
  # Checking takes time while the user waits, so see the plan's "The check
  # after a save" for why these.
  # @param level [String] internal name of the form's level, e.g., "0"
  # @param continue [Boolean] is the user going to keep editing?
  # @return [Array<Symbol>] members of LINK_FIELDS
  def link_fields_to_check(level, continue:)
    changed = edited_fields
    affected = changed.filter_map { |field| AFFECTED_LINK_FIELD[field] }.uniq
    form = FORM_LINK_FIELDS[level]
    return affected if continue || form.nil? # E.g., the permissions form
    return LINK_FIELDS if changed.empty?

    affected | form
  end

  # Soon check the links on this form, to make the check after a save faster.
  # @param level [String] internal name of the form's level, e.g., "0"
  # @return [void]
  def precheck_links(level)
    LinkPrechecker.enqueue("#{id}/#{level}", values_at(*FORM_LINK_FIELDS[level]))
  end

  # The check after a save; see the plan's "The check after a save".
  # Only a success changes anything (it clears the URL's entry): one quick
  # try is too weak to count as a failure.
  # @param fields [Array<Symbol>] check these fields' URLs, in this order;
  #   see link_fields_to_check
  # @param checker [LinkChecker, nil] injectable for testing
  # @return [Hash{Symbol=>Array<Array>}] :fail and :timeout (if any), each
  #   listing the first field each such URL is in and the URL as written there
  def check_links_after_save!(fields, checker: nil)
    locations = link_locations(fields)
    checker ||= LinkChecker.new(
      retries: 0, timeout: LINK_CHECK_SAVE_TIMEOUT,
      max_total_duration: LINK_CHECK_SAVE_MAX_DURATION, timeout_result: :timeout,
      skip_dead_sites: true, cache: LinkChecker.shared_status_cache(locations.keys)
    )
    results = locations.keys.group_by { |url| checker.url_status(url) }
    apply_link_results(results.fetch(:ok, []).index_with(:ok)) if pending_findings.present?
    results.slice(:fail, :timeout).transform_values { |urls| urls.map { |url| locations[url].first } }
  end

  # Find these URLs, so that we can show people where they are.
  # @param fields [Array<Symbol>] look in these members of LINK_FIELDS
  # @param urls [Array<String>]
  # @return [Hash{String=>Array<Integer>}] field => which of the links that
  #   readers see in it have those URLs, counting from 1
  def link_numbers(fields, urls)
    urls = urls.to_set { |url| LinkChecker.normalize_url(url) }
    numbers =
      fields.to_h do |field|
        links = BASE_URL_FIELDS.include?(field) ? [self[field]] : LinkChecker.rendered_links(self[field])
        [field.name, links.filter_map.with_index(1) { |link, i| i if urls.include?(LinkChecker.normalize_url(link)) }]
      end
    numbers.compact_blank
  end

  # Edit justifications, usually to replace broken links, or homepage_url (if
  # field is "homepage_url", old must be its whole value). We make every edit
  # that we can, and save once, so the project gets at most one new version.
  # We trust that whoever asks has checked that the new text is right.
  # @param edits [Array<Array>] each [field, old, new] to replace a link, or
  #   [field, old, new, links] to replace other text (e.g., to fix a link's
  #   syntax), where links are all the links readers should see in the field
  #   afterward
  # @return [Array<String, nil>] for each edit, why we rejected it, or nil
  #   if we made it
  def replace_links!(edits)
    problems = []
    with_lock do
      old_levels = [badge_level, baseline_badge_level]
      problems = edits.map { |edit| edit_field(*edit) }
      if problems.any?(&:nil?)
        # Forget failures of URLs we no longer use
        entries = LinkFailureState.parse(pending_findings).slice(*link_urls_in_use)
        write_link_failures(entries, true, false, false, old_levels)
      end
    end
    self.class.__send__(:purge_project_cdn_data, self) if problems.any?(&:nil?)
    problems
  end

  # Record that the owner's warning covered these URLs (or was skipped).
  def mark_links_notified(urls, today)
    with_lock do
      entries = LinkFailureState.parse(pending_findings)
      urls.each { |url| entries[url] &&= entries[url].merge(notified_on: today) }
      write_link_columns(pending_findings: LinkFailureState.dump(pending_findings, entries))
    end
  end

  # Do these broken links mean that a justification no longer counts? Not
  # if it cites another link that we haven't marked broken. That can be
  # wrong (e.g., "because of X and Y"), but we'd rather not take away a badge
  # over what's often only an extra example.
  # @param criterion [Symbol]
  # @param urls [Array<String>] normalized URLs the justification cites,
  #   except any already marked broken
  # @param broken [Array<String>] the ones that are broken
  # @param only_if_required [Boolean] see BROKEN_LINK_ONLY_IF_URL_REQUIRED
  # @return [Boolean]
  def answer_lost?(criterion, urls, broken, only_if_required: BROKEN_LINK_ONLY_IF_URL_REQUIRED)
    return false if broken.empty? || (urls - broken).any?

    !only_if_required ||
      Criteria.get_levels(criterion).any? { |level| Criteria[level][criterion].met_url_required? }
  end

  # Check URLs for the batch.
  # @return [Hash] the project id, URL => result, whether it's the
  #   whole-project rotation, and the URLs that had entries before
  def link_check(checker, urls, rotation)
    {
      id: id, rotation: rotation,
      results: urls.index_with { |url| checker.url_status(url) },
      prior: LinkFailureState.parse(pending_findings).keys
    }
  end

  # @return [Set<String>] URLs in use whose re-check is due
  def due_link_urls(today)
    due = LinkFailureState.parse(pending_findings).select { |_url, e| e[:recheck_on] <= today }
    link_urls_in_use & due.keys
  end

  private

  # The fields that the last save really edited. We omit fields that people
  # can't edit (e.g., updated_at), and nil that became '', because browsers
  # send '' for every blank field.
  # @return [Array<Symbol>]
  def edited_fields
    names = saved_changes.reject { |_name, (old, new)| old.presence == new.presence }.keys
    names.map(&:to_sym) & Project::PROJECT_EDITABLE_FIELDS
  end

  # Make one edit, if it changes only the links that readers see as expected.
  # @return [String, nil] why we rejected it, or nil if we made it
  def edit_field(field, old, new, expected = nil)
    return edit_homepage_url(old, new) if field == 'homepage_url'
    return "it isn't a justification" if LINK_CRITERIA.none? { |c| c.justification.to_s == field }

    links = LinkChecker.rendered_links(self[field])
    problem, text = expected ? replace_text(self[field], links, old, new, expected) : replace_link(self[field], links, old, new)
    return problem if problem
    return 'the result is too long' if text.length > Project::MAX_TEXT_LENGTH

    self[field] = text
    nil
  end

  # @return [String, nil] why we rejected it, or nil if we made it
  def edit_homepage_url(old, new)
    return "it doesn't have that URL" if self[:homepage_url] != old

    # Our save skips validation (see save_link_edits!), so do this field's now.
    self[:homepage_url] = new
    self.class.validators_on(:homepage_url).each { |validator| validator.validate(self) }
    return if new.present? && errors[:homepage_url].empty?

    self[:homepage_url] = old
    "the new URL isn't acceptable"
  ensure
    errors.delete(:homepage_url)
  end

  # @return [Array(String, String)] why we can't (or nil), and the new text
  def replace_link(text, links, old, new)
    return "the new URL isn't acceptable" unless acceptable_link?(new)
    return "it doesn't have that link" if links.exclude?(old)

    text = text_with_link_replaced(text, links, old, new)
    text ? [nil, text] : "we can't replace just that link"
  end

  # @param links [Array<String>] the links that readers see now
  # @param expected [Array<String>] and those they should see afterward
  # @return [Array(String, String)] why we can't (or nil), and the new text
  def replace_text(text, links, old, new, expected)
    before, after, *others = text.to_s.split(old, -1)
    return "it doesn't have that text exactly once" if old.empty? || after.nil? || others.any?

    text = "#{before}#{new}#{after}"
    return "the new text isn't acceptable" unless TextValidator.new(attributes: [:text]).text_acceptable?(text)
    return "the new URL isn't acceptable" unless (expected - links).all? { |link| acceptable_link?(link) }

    LinkChecker.rendered_links(text) == expected ? [nil, text] : "it wouldn't have the links we expect"
  end

  def acceptable_link?(url)
    REPLACEMENT_URL.match?(url) && !SecurityUtils.dubious_url?(url)
  end

  # @return [String, nil] the new text, or nil if any other link would change
  def text_with_link_replaced(text, links, old, new)
    # We split on the String because users write these URLs, and we never
    # build a regex from untrusted data (see DynamicRegexAuditTest).
    first, *others = text.split(old, -1)
    text = first + others.map { |after| "#{LONGER_URL.match?(after) ? old : new}#{after}" }.join
    text if LinkChecker.rendered_links(text) == links.map { |link| link == old ? new : link }
  end

  # Final for a justification URL: mark each justification that cites it.
  # @return [Boolean] true if anything changed
  # It changes the project, so it isn't a predicate despite the Boolean.
  # rubocop:disable-next Naming/PredicateMethod
  def mark_broken_link(url, first_failed_on)
    LINK_CRITERIA.map do |criterion|
      urls = urls_in_field(criterion.justification)
      next false unless urls.key?(url)

      mark_justification(criterion, urls, url, first_failed_on.iso8601)
      true
    end.any?
  end

  # If the justification no longer counts, put the marker at its start and
  # change Met to "?" (we've lost the evidence, not shown it's unmet).
  # Otherwise, put the marker at its end, which changes no answer.
  def mark_justification(criterion, urls, url, date_str)
    field = criterion.justification
    if answer_lost?(criterion, urls.keys, [url])
      self[field] = LinkChecker.format_broken_prefix(self[field], urls[url], date_str)
      self[criterion.status] = CriterionStatus::UNKNOWN if self[criterion.status] == CriterionStatus::MET
    else
      self[field] = LinkChecker.format_broken_suffix(self[field], urls[url], date_str)
    end
  end

  # Save the new pending_findings and its derived columns, and any edits to
  # the owner's text. Without such edits it's only bookkeeping.
  # rubocop:disable-next Metrics/MethodLength, Metrics/ParameterLists
  def write_link_failures(entries, edited, confirmed, rotation, old_levels)
    columns = {
      pending_findings: LinkFailureState.dump(pending_findings, entries),
      # Only links have re-checks so far; another kind must fold in its own.
      recheck_due_on: LinkFailureState.recheck_due(entries)
    }
    columns[:last_link_check_at] = Time.now.utc if rotation
    if confirmed
      columns[:unreported_broken_link_warning] = 1
      columns[:broken_link_notification_send_attempts] = 0
    end
    unless edited
      changed = columns.any? { |column, value| self[column] != value }
      write_link_columns(columns) if changed
      return
    end
    assign_attributes(columns)
    save_link_edits!(old_levels)
  end

  # Save our edits to the owner's text. This is a real content change, so
  # PaperTrail records it; touch: false keeps updated_at, which inactivity
  # reminders use.
  def save_link_edits!(old_levels)
    update_badge_percentages
    self.class.__send__(:record_pending_losses, self, *old_levels)
    # Skip Rails' validation of the project's fields, for one narrow case:
    # some field *unrelated* to the broken link is invalid, because we added
    # or tightened a rule after the project was last saved (e.g., a criterion
    # stopped allowing N/A). Rails validates every field, so that old value
    # would block this save, and we'd fail again every day.
    # This does NOT skip any link checking: we get here only once a link has
    # failed long enough to be Final, or to replace a broken link. It's safe
    # because we only add markers, change Met to "?", and use new URLs that
    # edit_field has checked. Saves of users' edits must still validate.
    PaperTrail.request(whodunnit: SYSTEM_USER_ID) do
      save!(touch: false, validate: false)
    end
  end

  # Write bookkeeping columns, and keep this object in step with them.
  def write_link_columns(columns)
    self.class.write_bookkeeping_columns(self, columns)
    assign_attributes(columns)
    clear_attribute_changes(columns.keys)
  end

  def final_urls(entries)
    entries.select { |_url, entry| entry[:final_on] }.keys
  end

  # Tell the log list when an automated edit changed a badge level.
  def notify_if_levels_changed(old_metal_level, old_baseline_level)
    [[old_metal_level, badge_level], [old_baseline_level, baseline_badge_level]]
      .each do |old_level, new_level|
        next if new_level == old_level

        ReportMailer.project_status_change(self, old_level, new_level).deliver_now
      end
  end

  # Class methods (ActiveSupport::Concern extends Project with these).
  module ClassMethods
    # The daily batch; see the plan's "The batch". If the canary or the
    # safeguard says our own network is the problem, it changes nothing.
    # @param today [Date]
    # @param max_projects [Integer] the rotation's limit (0 turns it off)
    # @return [Hash] the run's summary, also emailed to the log list
    # rubocop:disable-next Metrics/MethodLength, Metrics/AbcSize
    def check_projects_links(today: Time.now.utc.to_date, max_projects: MAX_LINK_CHECKS)
      stopped_hosts = {}
      cache = {} # Per run; never the save check's shared cache
      new_checker =
        lambda do
          LinkChecker.new(
            max_total_duration: LINK_CHECK_MAX_DURATION,
            cache: cache, stopped_hosts: stopped_hosts
          )
        end
      summary = { confirmed: {}, final: {}, stopped_hosts: stopped_hosts }
      checks = []
      canary = new_checker.call
      if LINK_CANARY_URLS.all? { |url| canary.url_status(url) == :ok }
        checks = link_checks(today, new_checker, max_projects)
        summary[:aborted] = 'safeguard' if link_safeguard_tripped?(checks)
      else
        summary[:aborted] = 'canary'
      end
      apply_link_checks(checks, today, summary) unless summary[:aborted]
      summary.merge!(link_check_statistics(checks, today))
      ReportMailer.report_broken_links_summary(summary).deliver_now
      summary
    end

    # Edit one project's links, for script/fix_broken_links.
    # @param id [Integer] the project
    # @param edits [Array<Array>] see replace_links!
    # @return [Array<String>] what we did about each one
    def replace_links(id, edits)
      edits.zip(find(id).replace_links!(edits)).map do |(field, old, new), problem|
        "#{problem ? "REJECTED (#{problem})" : 'CHANGED'}: project #{id} #{field} #{old} to #{new}".squish
      end
    end

    # Send warnings for Confirmed broken links, reusing the badge-loss
    # sending loop (cap, retries, and outcomes; see send_notifications).
    # @return [Integer] number of emails sent
    def send_broken_link_notifications
      send_notifications(
        select(BROKEN_LINK_NOTIFY_PROJECT_FIELDS)
          .where('unreported_broken_link_warning > 0').reorder(:id),
        MAX_BROKEN_LINK_NOTIFICATIONS, Project::NOTIFICATION_SERIES[:broken_link]
      ) { |project, user| send_broken_link_warning(project, user) }
    end

    private

    # Re-checks that are due, then the rotation. A project is checked
    # once per run.
    def link_checks(today, new_checker, max_projects)
      due = where(recheck_due_on: ..today)
            .reorder(:recheck_due_on, :id).limit(MAX_LINK_RECHECKS).to_a
      rotation = where.not(id: due.map(&:id))
                      .reorder(Arel.sql(LINK_CHECK_ORDER)).limit(max_projects)
      due.map { |p| p.link_check(new_checker.call, p.due_link_urls(today), false) } +
        rotation.map { |p| p.link_check(new_checker.call, p.link_urls_in_use, true) }
    end

    # Did too many rotation URLs fail that hadn't failed before? Then our
    # network or DNS probably broke mid-run.
    def link_safeguard_tripped?(checks)
      fresh =
        checks.select { |check| check[:rotation] }
              .flat_map { |check| check[:results].except(*check[:prior]).values }
      fresh.size >= LINK_ABORT_MIN_URLS &&
        fresh.count(:fail) * 100 > fresh.size * LINK_ABORT_PERCENT
    end

    def apply_link_checks(checks, today, summary)
      checks.each do |check|
        events = find(check[:id]).apply_link_results(
          check[:results], today: today, rotation: check[:rotation]
        )
        events.each { |event, urls| summary[event][check[:id]] = urls if urls.any? }
      rescue StandardError => e # Don't let one project stop the run
        Rails.logger.error("Link check of project #{check[:id]} failed: #{e.class}: #{e.message}")
        Sentry.capture_exception(e)
      end
    end

    # @return [Hash] result counts, the hosts that most often wouldn't
    #   answer, and the overdue re-check backlog
    def link_check_statistics(checks, today)
      results = checks.flat_map { |check| check[:results].to_a }
      inconclusive =
        results.filter_map { |url, r| URI.parse(url).host if r == :inconclusive }
      overdue = where(recheck_due_on: ...today)
      oldest = overdue.minimum(:recheck_due_on)
      {
        counts: results.map(&:last).tally,
        inconclusive_hosts: inconclusive.tally.max_by(5, &:last),
        overdue: overdue.count, oldest_overdue_days: oldest && (today - oldest).to_i
      }
    end

    # Warn about this project's Confirmed URLs not yet warned about,
    # leaving out any that work again. See the plan's "Sending the warning".
    # @return [Symbol] :sent, or :not_relevant if there's nothing to say
    def send_broken_link_warning(project, user)
      today = Time.now.utc.to_date
      checker = LinkChecker.new(max_total_duration: LINK_CHECK_MAX_DURATION)
      results = unwarned_links(project).keys.index_with { |url| checker.url_status(url) }
      # This reloads project, so unwarned_links below sees the result.
      project.apply_link_results(results.select { |_url, r| r == :ok }, today: today)
      links = unwarned_links(project)
      return :not_relevant if links.empty?

      ReportMailer.email_broken_links_owner(project, user, links).deliver_now!
      project.mark_links_notified(links.keys, today)
      :sent
    end

    def unwarned_links(project)
      LinkFailureState.parse(project.pending_findings)
                      .select { |_url, entry| entry[:confirmed_on] && !entry[:notified_on] }
    end
  end
end
