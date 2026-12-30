# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'

# When do we believe GitHub about a project's new home page? Name classes in
# lib/ only inside methods and tests; see database_boot_retry_test.rb.
class BrokenLinksHomePageTest < ActiveSupport::TestCase
  REPO = 'https://github.com/our/tool'
  OLD = 'https://old.example.org'
  NEW = 'https://new.example.com/tool'
  API = 'https://api.github.com/repos/our/tool'

  ARCHIVE = 'https://web.archive.org/web/2020/x'

  # @param website [String, nil] what GitHub says
  # @param works [Hash{String=>String}] working URL => where it leads
  # @return [Array<Array>] the proposed changes
  # rubocop:disable-next Metrics/ParameterLists
  def changes(website, works: { NEW => NEW }, repo: REPO, home: OLD, archived: false, not_there: true)
    stub_request(:get, API).to_return(status: 200, body: { homepage: website, archived: archived }.to_json)
    answers = { REPO => REPO }.merge(works)
    checker =
      Hash.new do |_hash, url|
        final = answers[url]
        BrokenLinks::Checker::Answer.new(status: final ? :ok : :fail, final_url: final || url, not_there: !final && not_there)
      end
    project = BrokenLinks::ProjectData.new('id' => 5, 'repo_url' => repo, 'homepage_url' => home)
    finder = BrokenLinks::Finder.new(project, checker: checker, github: nil)
    BrokenLinks::HomePage.new(project, finder, checker).changes
  end

  test 'we use the website that GitHub has for the repository' do
    expected = [[5, 'homepage_url', OLD, NEW, "its repository's website, according to GitHub"]]
    assert_equal expected, changes(NEW)
    assert_equal expected, changes("#{NEW}/") # As our site stores it
    assert_equal expected, changes(NEW, works: { NEW => 'https://www.example.com/tool/' })
    top = 'https://new.example.com'
    assert_equal top, changes(top, works: { top => "#{top}/" }).first[3]
  end

  test 'we change nothing if there is any doubt' do
    site = 'https://new.example.com'
    {
      'none' => changes(nil), 'empty' => changes(''), 'not a URL' => changes('new.example.com/tool'),
      'also broken' => changes("#{NEW}2"), 'same as before' => changes("#{OLD}/"),
      'the old one works' => changes(NEW, works: { NEW => NEW, "#{OLD}/" => "#{OLD}/" }),
      'the old one only gave no answer' => changes(NEW, not_there: false),
      'archived repository' => changes(NEW, archived: true),
      'repository is gone' => changes(NEW, works: { REPO => nil, NEW => NEW }),
      'not on GitHub' => changes(NEW, repo: 'https://gitlab.com/our/tool'), 'no home page' => changes(NEW, home: nil),
      'the repository itself' => changes("#{REPO.upcase.sub('HTTPS', 'https')}/", works: { 'https://github.com/OUR/TOOL' => REPO }),
      'part of the repository' => changes("#{REPO}#readme"),
      'part of the repository, elsewhere in it' => changes("#{REPO}/wiki", works: { "#{REPO}/wiki" => "#{REPO}/wiki" }),
      'redirects to the repository' => changes(NEW, works: { NEW => REPO }),
      'an archive' => changes(ARCHIVE, works: { ARCHIVE => ARCHIVE }),
      'redirects to another domain' => changes(NEW, works: { NEW => 'https://ads.example.net/tool' }),
      'redirects to a front page' => changes(NEW, works: { NEW => "#{site}/" }),
      'every page exists, e.g., a parked domain' => changes(NEW, works: { NEW => NEW, "#{site}/no-such-page-fd3b1c" => NEW })
    }.each { |why, found| assert_empty found, why }
  end

  test 'GitHub does not answer' do
    stub_request(:get, API).to_return({ status: 403 }).then.to_timeout
    2.times { assert_nil BrokenLinks::GithubStatus.of('our/tool') }
  end
end
