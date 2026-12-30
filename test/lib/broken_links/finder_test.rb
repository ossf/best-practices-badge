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

  # Stands in for GitHub's API
  def fake_github(answers)
    BrokenLinks::Github.new.tap do |github|
      github.define_singleton_method(:api) do |path|
        answers.fetch(path) { raise(KeyError, "Unexpected request: #{path}") }
      end
    end
  end

  def answer(**)
    BrokenLinks::Checker::Answer.new(**)
  end

  # @param works [Hash{String=>String}] working URL => where it leads
  def finder(works, github: {}, homepage: 'https://tool.example.org/', ask_ai: nil)
    checker = Hash.new { |_hash, url| answer(status: :fail, final_url: url, not_there: true) }
    works.each { |url, final| checker[url] = answer(status: :ok, final_url: final, not_there: false) }
    project = BrokenLinks::ProjectData.new('repo_url' => REPO, 'homepage_url' => homepage)
    BrokenLinks::Finder.new(project, checker: checker, github: fake_github(github), ask_ai: ask_ai)
  end

  def same(*urls)
    urls.index_with(&:itself)
  end

  def tree(*paths, **options)
    {
      'repos/our/tool' => { 'full_name' => 'our/tool', 'default_branch' => 'main' },
      'repos/our/tool/git/trees/main?recursive=1' =>
        { 'truncated' => false, 'tree' => paths.map { |path| { 'path' => path, 'type' => 'blob' } } }.merge(options)
    }
  end

  def rename(old, new, changes: 0)
    path = "repos/our/tool/commits?per_page=1&path=#{ERB::Util.url_encode(old)}"
    files = new ? [{ 'filename' => new, 'previous_filename' => old, 'changes' => changes }] : []
    { path => [{ 'sha' => old }], "repos/our/tool/commits/#{old}" => { 'files' => files } }
  end

  test 'a repository that moved without a redirect' do
    github = { 'repos/old/tool' => nil, 'repos/old/other' => nil }
    new_url = "#{REPO}/releases"
    found = finder(same(new_url), github: github).find('https://github.com/old/tool/releases')
    assert_equal [new_url, true], [found.url, found.same_page]
    assert_nil finder(same("#{REPO}/x"), github: github).find('https://github.com/old/other/x')
    assert_nil finder({}, github: github).find('https://github.com/old/tool/releases')
  end

  test 'files that moved within a repository' do
    no_rename = { "repos/our/tool/commits?per_page=1&path=#{ERB::Util.url_encode('a/File.java')}" => nil }
    [
      ['LICENSE.md', 'license.md', {}],
      ['CONTRIBUTING.md', '.github/CONTRIBUTING.md', rename('CONTRIBUTING.md', nil)],
      ['a/File.java', 'src/b/File.java', no_rename],
      ['CONDUCT.md', 'docs/behave.md', rename('CONDUCT.md', 'docs/behave.md')],
      ['x/cfg.cjs', 'x/cfg.mjs', rename('x/cfg.cjs', 'x/cfg.mjs', changes: 9)],
      ['one.md', 'three x.md', rename('one.md', 'two.md').merge(rename('two.md', 'three x.md'))]
    ].each do |old, new, history|
      new_url = "#{REPO}/blob/main/#{ERB::Util.url_encode(new).gsub('%2F', '/')}"
      found = finder(same(new_url), github: tree(new).merge(history)).find("#{REPO}/blob/master/#{old}")
      assert_equal new_url, found&.url, old
    end
  end

  test 'a default branch named for a version' do
    github = tree('LICENSE.md').transform_keys { |key| key.sub('/main?', '/2.12?') }
    github['repos/our/tool'] = { 'full_name' => 'our/tool', 'default_branch' => '2.12' }
    new_url = "#{REPO}/blob/HEAD/LICENSE.md"
    assert_equal new_url, finder(same(new_url), github: github).find("#{REPO}/blob/main/license.md")&.url
  end

  test 'files we must not guess about' do
    [
      ['requirements.txt', ['requirements_test.txt'], rename('requirements.txt', 'requirements_test.txt', changes: 5)],
      ['reqs.txt', ['reqs_test.txt'], rename('reqs.txt', 'reqs_test.txt')], # Same content, but a new purpose
      ['README.rst', ['sub/README.rst'], {}], # A generic name
      ['CHANGELOG.md', ['packages/a/CHANGELOG.md'], {}], # Only part of the project
      ['ci.yml', ['third_party/lib/ci.yml'], {}], # Someone else's
      ['ci.yml', ['a/ci.yml', 'b/ci.yml'], {}],
      ['gone.md', ['other.md'], {}]
    ].each do |old, paths, history|
      history = rename(old, nil) if history.empty?
      works = same(*paths.map { |path| "#{REPO}/blob/main/#{path}" })
      assert_nil finder(works, github: tree(*paths).merge(history)).find("#{REPO}/blob/main/#{old}"), old
    end
    works = same("#{REPO}/blob/main/docs/a.md")
    # A tag is a specific version; an incomplete list can't show a name is unique
    assert_nil finder(works, github: tree('docs/a.md')).find("#{REPO}/blob/v1.0/a.md")
    assert_nil finder(works, github: tree('docs/a.md', 'truncated' => true)).find("#{REPO}/blob/main/a.md")
    assert_nil finder(works, github: tree('docs/a.md')).find("#{REPO}/isues")
    # Renamed endlessly
    loop_history = rename('a.md', 'b.md').merge(rename('b.md', 'a.md'))
    assert_nil finder({}, github: tree('c.md').merge(loop_history)).find("#{REPO}/blob/main/a.md")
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
      'https://evil.example.com/y', 'https://nottool.example.org/y', 'https://github.com/evil/tool/wiki',
      'https://web.archive.org/web/2020/https://docs.example.net/x', 'https://tool.example.org/', 'https://tool.example.org',
      REPO, "#{REPO}/", 'https://docs.example.net/y(z)', 'https://docs.example.net:x/y', 'https://', old
    ]
    works = same(*ok, *refused)
    (ok.product([true]) + refused.product([false])).each do |new, accepted|
      found = finder(works, ask_ai: ->(_url) { new }).find(old)
      accepted ? assert_equal([new, 'found by AI', false], found&.deconstruct_keys(nil)&.values) : assert_nil(found, new)
    end
    assert_nil finder({}, ask_ai: ->(_url) { ok.first }).find(old)
    assert_nil finder(works, ask_ai: ->(_url) {}).find(old)
    redirected = { ok.first => 'https://evil.example.com/y' }
    assert_nil finder(redirected, ask_ai: ->(_url) { ok.first }).find(old)
  end

  test 'an unusable project URL allows nothing extra' do
    scope = BrokenLinks::Scope.new(['https://exa mple.org:x/', nil])
    assert scope.exclude?('https://a.example.org/', 'https://b.example.org/')
  end
end
