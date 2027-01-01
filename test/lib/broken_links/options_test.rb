# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'

class BrokenLinksOptionsTest < ActiveSupport::TestCase
  DEFAULTS = BrokenLinks::Options::DEFAULTS

  # What this command line changes from the defaults
  def parse(line)
    (BrokenLinks::Options.parse(line.split).to_a - DEFAULTS.to_a).to_h
  end

  test 'by default, use staging and change nothing' do
    assert_equal({ ids: [] }, parse(''))
    assert_equal 'staging', DEFAULTS[:site]
  end

  test 'each option' do
    {
      '126 10435' => { ids: [126, 10_435] },
      '--production --limit 010 --days=0' => { site: 'production', limit: 10, days: 0, ids: [] },
      '--apply 126' => { apply: true, ids: [126] },
      '--days 0 126' => { days: 0, ids: [126] }, # Ask the AI again
      '--production --apply-newest' => { site: 'production', file: :newest, ids: [] },
      '--apply-file f.tsv --production' => { site: 'production', file: 'f.tsv', ids: [] },
      '--no-ai --no-compartment' => { ai: false, compartment: false, ids: [] },
      '--ai-dir d --ai-timeout 9' => { ai_dir: 'd', timeout: 9, ids: [] }
    }.each { |line, expected| assert_equal expected, parse(line), line }
  end

  test 'reject what is not clear, instead of ignoring it' do
    {
      '--app' => '--app', # Not an abbreviation of --apply
      '--limit -1' => '-1',
      '--limit' => '--limit',
      '--apply-file' => '--apply-file',
      'x126' => 'Not a project ID: x126',
      '0' => 'Not a project ID: 0',
      '--apply-newest 126' => "You can't use --apply-newest with 126",
      '--apply-newest --limit 3' => "You can't use --apply-newest with --limit",
      '--apply --apply-file f.tsv' => "You can't use --apply-file with --apply",
      '--apply-file f.tsv --apply-newest' => "You can't use --apply-file with --apply-newest",
      '--limit 3 126' => "You can't use --limit with a PROJECT_ID"
    }.each do |line, expected|
      error = assert_raises(BrokenLinks::Options::Error, line) { parse(line) }
      assert_includes error.message, expected
    end
  end

  test 'help' do
    help = parse('--apply-newest 126 --help')[:help]
    assert_match(/--limit N +With no PROJECT_ID, do at most N projects \(default 5\)$/, help)
    examples = help.scan(%r{^ {4}script/fix_broken_links (.*)}).map { |(line)| parse(line) }
    assert_equal [
      { limit: 3, ids: [] }, { file: :newest, ids: [] }, { site: 'production', limit: 3, apply: true, ids: [] }
    ], examples
  end
end
