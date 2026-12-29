# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'

# The transition table in docs/broken_link_checking_plan.md, cell by cell.
# rubocop:disable-next Metrics/ClassLength
class LinkFailureStateTest < ActiveSupport::TestCase
  # R = 3, K = 3, D = 6, G = 14, S = 30, independent of the environment.
  SETTINGS = LinkFailureState::Settings.new(
    recheck_days: 3, confirm_failures: 3, confirm_days: 6,
    grace_days: 14, stale_days: 30
  )
  DAY0 = Date.new(2026, 12, 1)

  def day(n)
    DAY0 + n
  end

  def step(entry, result, on, base_url: false)
    LinkFailureState.transition(entry, result, day(on), base_url: base_url, settings: SETTINGS)
  end

  # Fail on each of these days, starting from no entry.
  def fail_on(*days)
    days.reduce([nil, :none]) { |(entry, _event), n| step(entry, :fail, n) }
  end

  def confirmed_entry
    entry, event = fail_on(0, 3, 6)
    assert_equal :confirmed, event
    entry
  end

  test 'None: only a failure creates a Suspect entry' do
    assert_equal [nil, :none], step(nil, :ok, 0)
    assert_equal [nil, :none], step(nil, :inconclusive, 0)
    assert_equal(
      [{ first_failed_on: day(0), last_failed_on: day(0), failures: 1, recheck_on: day(3) }, :none],
      step(nil, :fail, 0)
    )
  end

  test 'Suspect: success clears; inconclusive waits R days; one failure per day' do
    entry, = fail_on(0)
    assert_equal [nil, :none], step(entry, :ok, 2)
    assert_equal [entry.merge(recheck_on: day(5)), :none], step(entry, :inconclusive, 2)
    assert_equal [entry, :none], step(entry, :fail, 0)
    assert_equal(
      [entry.merge(failures: 2, last_failed_on: day(2), recheck_on: day(5)), :none],
      step(entry, :fail, 2)
    )
  end

  test 'confirming needs both K failures and D days' do
    assert_equal 3, fail_on(0, 1, 2).first[:failures] # K, but not D
    assert_nil fail_on(0, 1, 2).first[:confirmed_on]
    assert_nil fail_on(0, 7).first[:confirmed_on] # D, but not K
    entry = confirmed_entry
    assert_equal day(6), entry[:confirmed_on]
    assert_equal day(9), entry[:recheck_on]
    assert_equal day(20), LinkFailureState.deadline(entry, SETTINGS)
  end

  test 'Confirmed: re-checks by the deadline, and only a failure then is Final' do
    entry = confirmed_entry
    assert_equal [nil, :none], step(entry, :ok, 10)
    assert_equal day(20), step(entry, :inconclusive, 18).first[:recheck_on]
    assert_equal day(23), step(entry, :inconclusive, 20).first[:recheck_on]
    assert_equal(
      [entry.merge(last_failed_on: day(9), recheck_on: day(12)), :none],
      step(entry, :fail, 9)
    )
    assert_equal day(20), step(entry, :fail, 18).first[:recheck_on]
    assert_equal [nil, :final], step(entry, :fail, 20)
    final, event = step(entry, :fail, 20, base_url: true)
    assert_equal :final, event
    assert_equal({ final_on: day(20), recheck_on: day(50) }, final.slice(:final_on, :recheck_on))
  end

  test 'Final base URL: re-checked every S days until it works' do
    final, = step(confirmed_entry, :fail, 20, base_url: true)
    assert_equal [final.merge(recheck_on: day(80)), :none], step(final, :fail, 50, base_url: true)
    assert_equal [final.merge(recheck_on: day(80)), :none], step(final, :inconclusive, 50, base_url: true)
    assert_equal [nil, :none], step(final, :ok, 50, base_url: true)
  end

  test 'entries expire after S days without a counted failure, except Final' do
    suspect, = fail_on(0)
    assert_not LinkFailureState.expired?(suspect, day(29), SETTINGS)
    assert LinkFailureState.expired?(suspect, day(30), SETTINGS)
    assert LinkFailureState.expired?(confirmed_entry, day(36), SETTINGS)
    final, = step(confirmed_entry, :fail, 20, base_url: true)
    assert_not LinkFailureState.expired?(final, day(500), SETTINGS)
  end

  test 'recheck_due is the earliest recheck_on' do
    assert_nil LinkFailureState.recheck_due({})
    entries = { 'a' => { recheck_on: day(5) }, 'b' => { recheck_on: day(2) } }
    assert_equal day(2), LinkFailureState.recheck_due(entries)
  end

  test 'parse round-trips dump and drops anything malformed' do
    entries = { 'https://x.org/' => confirmed_entry }
    text = LinkFailureState.dump(nil, entries)
    assert_equal entries, LinkFailureState.parse(text)
    assert_nil LinkFailureState.dump(text, {})
    [nil, '', 'not json', '[1]', '{"links":3}'].each do |bad|
      assert_equal({}, LinkFailureState.parse(bad))
    end
    raw = JSON.parse(text)['links'].values.first
    bad = {
      'https://x.org/' => raw, 'no-date' => { 'failures' => 1 },
      'bad-date' => raw.merge('recheck_on' => '2026-13-01'),
      'bad-count' => raw.merge('failures' => '1'), 'not-a-hash' => 3
    }
    assert_equal entries, LinkFailureState.parse({ links: bad }.to_json)
    many = (1..250).to_h { |n| ["https://x.org/#{n}", raw] }
    assert_equal LinkFailureState::MAX_ENTRIES, LinkFailureState.parse({ links: many }.to_json).size
  end

  test 'dump replaces only our kind of finding' do
    other = '{"crashes":{"x":1}}'
    entries = { 'https://x.org/' => confirmed_entry }
    text = LinkFailureState.dump(other, entries)
    assert_equal({ 'x' => 1 }, JSON.parse(text)['crashes'])
    assert_equal entries, LinkFailureState.parse(text)
    assert_equal other, LinkFailureState.dump(text, {})
  end
end
