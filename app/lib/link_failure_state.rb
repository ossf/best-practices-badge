# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

# The rules for one URL's entry in the "links" part of
# Project#pending_findings, as pure functions so they're easy to test. An entry is a Hash with Date values
# (:first_failed_on, :last_failed_on, :recheck_on, and once they happen
# :confirmed_on, :notified_on, :final_on) and Integer :failures.
# docs/broken_link_checking_plan.md, "States and transitions", explains
# the states (Suspect, Confirmed, Final) and why the rules are what they
# are; this is its implementation.
module LinkFailureState
  # R, K, D, G, and S in the plan.
  Settings = Data.define(
    :recheck_days, :confirm_failures, :confirm_days, :grace_days, :stale_days
  )
  SETTINGS = Settings.new(
    recheck_days: (ENV['BADGEAPP_LINK_RECHECK_DAYS'] || 3).to_i,
    confirm_failures: (ENV['BADGEAPP_LINK_CONFIRM_FAILURES'] || 3).to_i,
    confirm_days: (ENV['BADGEAPP_LINK_CONFIRM_DAYS'] || 6).to_i,
    grace_days: (ENV['BADGEAPP_BROKEN_LINK_GRACE_DAYS'] || 14).to_i,
    stale_days: (ENV['BADGEAPP_LINK_STALE_DAYS'] || 30).to_i
  )

  # URLs come only from the project's own fields, so this is a backstop.
  MAX_ENTRIES = 200

  # pending_findings is a JSON object with one key per kind of finding,
  # so later checks can keep their own state beside ours. We read and
  # write only this key, and keep the others as they are.
  KIND = 'links'

  REQUIRED_DATES = %i[first_failed_on last_failed_on recheck_on].freeze
  OPTIONAL_DATES = %i[confirmed_on notified_on final_on].freeze

  module_function

  # Apply one check result to one URL's entry.
  # @param entry [Hash, nil] the URL's entry, nil if none
  # @param result [Symbol] :ok, :fail, or :inconclusive
  # @param today [Date] the date of the check
  # @param base_url [Boolean] true if it's the homepage_url or repo_url
  # @param settings [Settings]
  # @return [Array(Hash, Symbol)] the new entry (nil to delete it), and
  #   the event: :none, :confirmed, or :final
  def transition(entry, result, today, base_url:, settings: SETTINGS)
    return [nil, :none] if result == :ok
    return [result == :fail ? new_entry(today, settings) : nil, :none] if entry.nil?
    return [entry.merge(recheck_on: today + settings.stale_days), :none] if entry[:final_on]
    return confirmed(entry, result, today, base_url, settings) if entry[:confirmed_on]

    suspect(entry, result, today, settings)
  end

  # @return [Boolean] true if a Suspect or Confirmed entry has had no
  #   counted failure for too long (Final entries never expire)
  def expired?(entry, today, settings = SETTINGS)
    !entry[:final_on] && today - entry[:last_failed_on] >= settings.stale_days
  end

  # @return [Date] the day on or after which a still-failing Confirmed
  #   URL becomes Final
  def deadline(entry, settings = SETTINGS)
    entry[:confirmed_on] + settings.grace_days
  end

  # @param entries [Hash{String=>Hash}]
  # @return [Date, nil] the earliest recheck_on, nil if there are no entries
  def recheck_due(entries)
    entries.values.pluck(:recheck_on).min
  end

  # Read our entries defensively: drop malformed ones, enforce the cap.
  # @param text [String, nil] the stored pending_findings
  # @return [Hash{String=>Hash}] normalized URL => entry
  def parse(text)
    links = findings(text)[KIND]
    return {} unless links.is_a?(Hash)

    links.first(MAX_ENTRIES).to_h.transform_values { |raw| parse_entry(raw) }.compact
  end

  # @param text [String, nil] the stored pending_findings
  # @param entries [Hash{String=>Hash}] our new entries
  # @return [String, nil] pending_findings to store, nil if it's empty
  #   (the usual case, and NULL costs nothing to store)
  def dump(text, entries)
    data = findings(text).except(KIND)
    data[KIND] = entries if entries.any?
    data.empty? ? nil : data.to_json
  end

  # @return [Hash] all kinds of findings; {} if there are none or the
  #   text isn't a JSON object
  def findings(text)
    data = text.present? ? JSON.parse(text) : {}
    data.is_a?(Hash) ? data : {}
  rescue JSON::ParserError
    {}
  end

  def new_entry(today, settings)
    {
      first_failed_on: today, last_failed_on: today, failures: 1,
      recheck_on: today + settings.recheck_days
    }
  end

  # A failure counts only on a later day than the last counted one.
  def suspect(entry, result, today, settings)
    if result == :inconclusive
      return [entry.merge(recheck_on: today + settings.recheck_days), :none]
    end
    return [entry, :none] if today <= entry[:last_failed_on]

    entry = entry.merge(failures: entry[:failures] + 1, last_failed_on: today)
    if entry[:failures] >= settings.confirm_failures &&
       today - entry[:first_failed_on] >= settings.confirm_days
      entry = entry.merge(confirmed_on: today)
      return [entry.merge(recheck_on: grace_recheck(entry, today, settings)), :confirmed]
    end
    [entry.merge(recheck_on: today + settings.recheck_days), :none]
  end

  def confirmed(entry, result, today, base_url, settings)
    if result == :fail
      if today >= deadline(entry, settings)
        # A base URL keeps its entry, so it can't start a new cycle.
        final = entry.merge(final_on: today, recheck_on: today + settings.stale_days)
        return [base_url ? final : nil, :final]
      end
      entry = entry.merge(last_failed_on: today)
    end
    [entry.merge(recheck_on: grace_recheck(entry, today, settings)), :none]
  end

  # Re-check by the deadline, so Final isn't late.
  def grace_recheck(entry, today, settings)
    due = deadline(entry, settings)
    today < due ? [today + settings.recheck_days, due].min : today + settings.recheck_days
  end

  def parse_entry(raw)
    return unless raw.is_a?(Hash) && raw['failures'].is_a?(Integer)

    entry = { failures: raw['failures'] }
    (REQUIRED_DATES + OPTIONAL_DATES).each do |key|
      value = raw[key.to_s]
      next if value.nil? && OPTIONAL_DATES.include?(key)

      entry[key] = Date.iso8601(value)
    end
    entry
  rescue Date::Error, TypeError
    nil
  end
  private_class_method :findings, :new_entry, :suspect, :confirmed, :grace_recheck, :parse_entry
end
