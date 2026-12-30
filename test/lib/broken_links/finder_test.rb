# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'

# Which replacements do we believe? No human checks them, so most of these
# cases are ones we must refuse.
# rubocop:disable-next Metrics/ClassLength
class BrokenLinksFinderTest < ActiveSupport::TestCase
  # Name classes in lib/ only inside methods and tests, so they load in the
  # process that runs the tests and coverage counts their load-time lines
  # (see database_boot_retry_test.rb).
  REPO = 'https://github.com/our/tool'

  # Stands in for a clone
  # @param paths [Array<String>] files in the default branch
  # @param renamed [Hash{String=>String}] old path => its path now
  # @param removed [Hash{String=>BrokenLinks::Commit}]
  def fake_github(paths: [], renamed: {}, removed: {})
    BrokenLinks::Github.new(Rails.root.join('tmp/no-such-clones').to_s).tap do |github|
      github.define_singleton_method(:paths) { |_name| paths.index_with { |path| path.include?('.') ? 'blob' : 'tree' } }
      github.define_singleton_method(:renamed_path) { |_name, path| renamed[path] }
      github.define_singleton_method(:removed_by) { |_name, path| removed[path] }
      github.define_singleton_method(:clone) { |name| "clone of #{name}" }
      github.define_singleton_method(:git) { |*| "main\n" }
    end
  end

  def answer(**)
    BrokenLinks::Checker::Answer.new(**)
  end

  # @param works [Hash{String=>String}] working URL => where it leads
  def finder(works, github: {}, homepage: 'https://tool.example.org/', ask_ai: nil)
    checker = Hash.new { |_hash, url| answer(status: :fail, final_url: url, not_there: true) }
    works.reverse_merge(REPO => REPO).each { |url, final| checker[url] = answer(status: :ok, final_url: final, not_there: false) }
    project = BrokenLinks::ProjectData.new('repo_url' => REPO, 'homepage_url' => homepage)
    BrokenLinks::Finder.new(project, checker: checker, github: fake_github(**github), ask_ai: ask_ai)
  end

  def same(*urls)
    urls.index_with(&:itself)
  end

  test 'a repository that moved without a redirect' do
    new_url = "#{REPO}/releases"
    found = finder(same(new_url)).find('https://github.com/old/tool/releases')
    assert_equal [new_url, true], [found.url, found.same_page]
    assert_nil finder(same("#{REPO}/x")).find('https://github.com/old/other/x')
    assert_nil finder({}).find('https://github.com/old/tool/releases')
  end

  test 'files that moved within a repository' do
    [
      ['LICENSE.md', 'license.md', {}], ['CONTRIBUTING.md', '.github/CONTRIBUTING.md', {}],
      ['a/File.java', 'src/b/File.java', {}], ['CONDUCT.md', 'docs/be have.md', { 'CONDUCT.md' => 'docs/be have.md' }],
      ['docs/proposals', 'plans', { 'docs/proposals' => 'plans' }]
    ].each do |old, new, renamed|
      kind = new.include?('.') ? 'blob' : 'tree'
      new_url = "#{REPO}/#{kind}/main/#{new.sub(' ', '%20')}"
      found = finder(same(new_url), github: { paths: [new], renamed: renamed }).find("#{REPO}/#{kind}/master/#{old}")
      assert_equal new_url, found&.url, old
    end
    # We use the repository's current name
    works = { 'https://github.com/old/name' => REPO }.merge(same("#{REPO}/blob/main/docs/a.md"))
    found = finder(works, github: { paths: ['docs/a.md'] }).find('https://github.com/old/name/blob/main/a.md')
    assert_equal "#{REPO}/blob/main/docs/a.md", found.url
  end

  test 'files we must not guess about' do
    [
      ['README.rst', ['sub/README.rst']], # A generic name
      ['CHANGELOG.md', ['packages/a/CHANGELOG.md']], # Only part of the project
      ['ci.yml', ['third_party/lib/ci.yml']], # Someone else's
      ['ci.yml', ['a/ci.yml', 'b/ci.yml']], ['gone.md', ['other.md']]
    ].each do |old, paths|
      works = same(*paths.map { |path| "#{REPO}/blob/main/#{path}" })
      assert_nil finder(works, github: { paths: paths }).find("#{REPO}/blob/main/#{old}"), old
    end
    github = { paths: ['docs/a.md'] }
    works = same("#{REPO}/blob/main/docs/a.md")
    assert_nil finder(works, github: github).find("#{REPO}/blob/v1.0/a.md") # A tag is a specific version
    assert_nil finder(works, github: github).find("#{REPO}/isues")
  end

  test 'we tell the AI about the commit that removed a file' do
    files = [['D', 'a.md'], ['M', 'b.toml'], ['R100', 'c', 'd']]
    commit = BrokenLinks::Commit.new(id: 'abc', date: '2026-01-02', message: 'Move a to b', files: files)
    asked = []
    ask = ->(url, &help) { (asked << [url, *help.call]) && nil }
    urls = ["#{REPO}/blob/main/a.md", "#{REPO}/blob/main/never.md", "#{REPO}/isues", 'https://docs.example.net/x', 'https://github.com/gone/x']
    urls.each { |url| finder({}, github: { removed: { 'a.md' => commit } }, ask_ai: ask).find(url) }
    cloned = { 'Cloned repository' => REPO }
    removed = {
      'Commit that removed it' => 'abc (2026-01-02): Move a to b', 'Other files that commit changed' => 'M b.toml; R c to d'
    }
    expected = [cloned.merge(removed), cloned, cloned, cloned, cloned]
    assert_equal urls.zip(expected, ['clone of our/tool'] * 5), asked

    # The project has no repository we can clone
    asked.clear
    finder({ REPO => nil }, ask_ai: ask).find(urls.last)
    assert_equal [[urls.last, {}, nil]], asked
  end

  test 'common changes to a site' do
    site = 'https://docs.example.net'
    {
      "#{site}/a/x.html" => "#{site}/a/x/", "#{site}/a/x.htm" => "#{site}/a/x", "#{site}/a/index.html" => "#{site}/a/",
      "#{site}/en/main/x" => "#{site}/en/latest/x", "#{site}/en/latest/x" => "#{site}/en/stable/x",
      'http://docs.example.net/x' => "#{site}/x"
    }.each { |old, new| assert_equal new, finder(same(new)).find(old)&.url, old }

    old = "#{site}/a/x.html"
    new = "#{site}/a/x/"
    refused = {
      'redirects to the front page' => { new => "#{site}/" },
      'redirects to another site' => { new => 'https://ads.example.com/x' },
      'says every page exists' => same(new, "#{site}/a/x", "#{site}/a/x/no-such-page-fd3b1c", "#{site}/a/no-such-page-fd3b1c")
    }
    refused.each { |why, works| assert_nil finder(works).find(old), why }
  end

  test "an AI's suggestion must be on a site we expect, specific, and work" do
    old = 'https://docs.example.net/x'
    ok = [
      'https://docs.example.net/y', 'https://tool.example.org/y', 'https://www.tool.example.org/y',
      'https://docs.tool.example.org/y', "#{REPO}/wiki/y", 'https://github.com/our/docs/blob/main/y.md'
    ]
    refused = [
      'https://evil.example.com/y', 'https://nottool.example.info/y', 'https://github.com/evil/tool/wiki',
      'https://web.archive.org/web/2020/https://docs.example.net/x', 'https://tool.example.org/', 'https://tool.example.org',
      REPO, "#{REPO}/", 'https://docs.example.net/y(z)', 'https://docs.example.net:x/y', 'https://', old
    ]
    works = same(*ok, *refused)
    (ok.product([true]) + refused.product([false])).each do |new, accepted|
      found = finder(works, ask_ai: ->(*) { new }).find(old)
      accepted ? assert_equal([new, 'found by AI', false], found&.deconstruct_keys(nil)&.values) : assert_nil(found, new)
    end
    assert_nil finder({}, ask_ai: ->(*) { ok.first }).find(old)
    assert_nil finder(works, ask_ai: ->(*) {}).find(old)
    redirected = { ok.first => 'https://evil.example.com/y' }
    assert_nil finder(redirected, ask_ai: ->(*) { ok.first }).find(old)
  end

  test 'what sites are the project\'s' do
    old = 'https://old.example.net/x'
    cited = %w[
      https://tool.example.com/a https://our.example.org/ https://docs.tool.example.edu/ https://unrelated.example.com/tool
      https://nottool.example.com/ https://wiki.example.com/ https://example.tool/ https://github.com/tool/other
    ]
    scope = BrokenLinks::Scope.new("#{REPO}.git", REPO, cited: cited)
    accepted = %w[https://tool.example.com/b https://our.example.org/b https://docs.tool.example.edu/b https://github.com/our/b]
    refused = %w[
      https://unrelated.example.com/b https://nottool.example.com/b https://example.tool/b https://tool.example.info/b
      https://wiki.example.com/b https://github.com/tool/other
    ]
    assert_equal(accepted, (accepted + refused).select { |url| scope.include?(url, old) })
    generic = BrokenLinks::Scope.new('https://github.com/our/wiki', nil, cited: cited)
    assert generic.exclude?('https://wiki.example.com/b', old)

    # The host can be the repository's whole name
    whole = BrokenLinks::Scope.new('https://github.com/our/tool.example', nil, cited: ['https://tool.example/a'])
    assert whole.include?('https://tool.example/b', old)
  end

  test 'other hosts in a registered domain, if they have the same owner' do
    scope = BrokenLinks::Scope.new(REPO, 'https://tool.example.co.uk/', cited: ['https://tool.example.com/a'])
    [
      ['https://docs.example.net/x', 'https://www.example.net/y', true], # The old link's domain
      ['https://docs.example.net/x', 'https://new.example.co.uk/y', true], # The home page's domain
      ['https://docs.example.net/x', 'https://other.co.uk/y', false],
      ['https://docs.example.net/x', 'https://other.example.com/y', false], # Only its name matched
      ['https://a.github.io/x', 'https://b.github.io/y', false], ['https://a.gitbooks.io/x', 'https://b.gitbooks.io/y', false],
      ['https://a.sourceforge.net/x', 'https://b.sourceforge.net/y', false], ['http://10.1.2.3/x', 'http://10.9.2.3/y', false],
      ['https://groups.google.com/g/x', 'https://sites.google.com/g/y', false], ['http://a/x', 'http://b/y', false]
    ].each { |old, new, accepted| assert_equal accepted, scope.include?(new, old), new }
  end

  test 'we say why we refused the AI' do
    works = same('https://evil.example.com/y', 'https://tool.example.org/').merge('https://docs.example.net/y' => 'https://evil.example.com/y')
    {
      'https://evil.example.com/y' => "it isn't on a site we accept", 'https://tool.example.org/' => "it isn't a specific page",
      'https://tool.example.org/gone' => "we can't confirm that it works",
      'https://docs.example.net/y' => "it redirects to a site we don't accept"
    }.each do |new, why|
      finder = finder(works, ask_ai: ->(_url) { new })
      assert_nil finder.find('https://docs.example.net/x')
      assert_equal [new, why], finder.refused
    end
  end

  test 'an unusable project URL allows nothing extra' do
    scope = BrokenLinks::Scope.new('https://exa mple.org:x/', nil, cited: ['https://exa mple.org:x/'])
    assert scope.exclude?('https://a.example.org/', 'https://b.example.net/')
  end
end
