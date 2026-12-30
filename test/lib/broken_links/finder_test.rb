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
  # @param links [Array<String>] what each of those commits added
  # @param never [Array<String>] paths that were never there
  def fake_github(paths: [], renamed: {}, removed: {}, links: [], never: [])
    BrokenLinks::Github.new(BrokenLinks::Worker.new('tmp/no-such-worker')).tap do |github|
      github.define_singleton_method(:paths) { |_name| paths.index_with { |path| path.include?('.') ? 'blob' : 'tree' } }
      github.define_singleton_method(:renamed_path) { |_name, path| renamed[path] }
      github.define_singleton_method(:removed_by) { |_name, path| removed[path] }
      github.define_singleton_method(:added_links) { |_name, _commit| links }
      github.define_singleton_method(:last_text) { |_name, _commit, path| "Moved to https://z.org/#{path}." }
      github.define_singleton_method(:never_there?) { |_name, path| never.include?(path) }
      github.define_singleton_method(:git) { |*| "main\n" }
    end
  end

  def answer(**)
    BrokenLinks::Checker::Answer.new(**)
  end

  # @param works [Hash{String=>String}] working URL => where it leads
  def finder(works, github: {}, homepage: 'https://tool.example.org/')
    checker = Hash.new { |_hash, url| answer(status: :fail, final_url: url, not_there: true) }
    works.reverse_merge(REPO => REPO).each { |url, final| checker[url] = answer(status: :ok, final_url: final, not_there: false) }
    project = BrokenLinks::ProjectData.new('repo_url' => REPO, 'homepage_url' => homepage)
    BrokenLinks::Finder.new(project, checker: checker, github: fake_github(**github))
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
      new_url = "#{REPO}/#{kind}/main/#{new.gsub(' ', '%20')}"
      found = finder(same(new_url), github: { paths: [new], renamed: renamed }).find("#{REPO}/#{kind}/master/#{old}")
      assert_equal new_url, found&.url, old
    end
    # We use the repository's current name
    works = { 'https://github.com/old/name' => REPO }.merge(same("#{REPO}/blob/main/docs/a.md"))
    found = finder(works, github: { paths: ['docs/a.md'] }).find('https://github.com/old/name/blob/main/a.md')
    assert_equal "#{REPO}/blob/main/docs/a.md", found.url
  end

  def blob(path, repo = REPO)
    "#{repo}/blob/main/#{path}"
  end

  test 'documents with another extension' do
    { 'README' => 'README.md', 'docs/Install.rst' => 'docs/install.md', 'LICENSE' => 'LICENSE.txt' }.each do |old, new|
      assert_equal blob(new), finder(same(blob(new)), github: { paths: [new] }).find(blob(old))&.url, old
    end
    [
      ['README', %w[README.md README.rst]], ['README', ['docs/README.md']], ['README.md', ['README.zh.md']],
      ['bin/run', ['bin/run.md']], ['setup.py', ['setup.md']], ['setup.md', ['setup.py']]
    ].each do |old, paths|
      assert_nil finder(same(*paths.map { |path| blob(path) }), github: { paths: paths }).find(blob(old)), old
    end
  end

  test 'links to files that omit /blob/BRANCH' do
    works = same(blob('README.md'), blob('docs/a+b.md'), "#{REPO}/tree/main/security")
    finder = finder(works, github: { paths: %w[README.md docs/a+b.md security] })
    assert_equal blob('README.md'), finder.find("#{REPO}/README.md").url
    assert_equal blob('docs/a%2Bb.md'), finder(same(blob('docs/a%2Bb.md')), github: { paths: ['docs/a+b.md'] })
      .find("#{REPO}/docs/a+b.md").url
    # The last is a directory here, but on GitHub it's a page about the project
    ['/b.md', '/blob/v1.0/README.md', '/contribute', '/security'].each { |rest| assert_nil finder.find("#{REPO}#{rest}"), rest }
  end

  SHARED = 'https://github.com/our/.github'

  # @param ours [Array<String>] the project's files
  # @param shared [Array<String>] the files in its owner's .github repository
  def shared_finder(ours, shared, exists: true)
    works = same(*shared.map { |path| blob(path, SHARED) }, *(exists ? [SHARED] : []))
    finder(works, github: { paths: ours }).tap do |finder|
      github = finder.instance_variable_get(:@github)
      ours_only = github.method(:paths).unbind.bind(github)
      github.define_singleton_method(:paths) do |name|
        name == 'our/.github' ? shared.index_with('blob') : ours_only.call(name)
      end
    end
  end

  test "files in the owner's .github repository" do
    { 'CODE_OF_CONDUCT.md' => 'CODE_OF_CONDUCT.md', '.github/SECURITY.md' => 'docs/security.rst' }.each do |old, new|
      assert_equal blob(new, SHARED), shared_finder(['a.c'], [new]).find(blob(old))&.url, old
    end
    old = 'SECURITY.md'
    {
      'the project has its own' => shared_finder(%w[.github/SECURITY.rst docs/SECURITY.txt], [old]),
      'we have no list of its files' => shared_finder([], [old]),
      'no such repository' => shared_finder(['a.c'], [old], exists: false),
      'not in it' => shared_finder(['a.c'], ['SUPPORT.md']),
      'more than one' => shared_finder(['a.c'], %w[SECURITY.md docs/SECURITY.md])
    }.each { |why, finder| assert_nil finder.find(blob(old)), why }
    # Projects cite this for their own rules, and other files aren't shared
    %w[CONTRIBUTING.md README.md src/SECURITY.md].each do |path|
      assert_nil shared_finder(['a.c'], [path]).find(blob(path)), path
    end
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
    assert_nil finder(works, github: github).find("#{REPO}/old-issues")
  end

  def commit(**)
    BrokenLinks::Commit.new(id: 'abc', date: '2026-01-02', message: 'Move a to b', files: [], **)
  end

  test 'what we tell the AI about a removed file' do
    removed = { 'a-page.md' => commit(files: [['D', 'a-page.md'], ['M', 'b.toml'], ['R100', 'c', 'd']]) }
    works = { 'https://github.com/old/name' => REPO }
    paths = %w[new/A_Page_2.md b.toml page]
    finder = finder(works,
                    github: { paths: paths, removed: removed, links: %w[https://x.org/ https://y.org/], never: %w[never.md] })
    clues = finder.clues('https://github.com/old/name/blob/main/a-page.md')
    assert_equal 'our/tool', clues.name
    expected = {
      'git' => 'removed by commit abc (2026-01-02): Move a to b', 'that commit also changed' => 'M b.toml; R c to d',
      'that commit added links to' => 'https://x.org/ https://y.org/',
      'it last said' => 'Moved to https://z.org/a-page.md.', 'it last linked to' => 'https://z.org/a-page.md.',
      'files there now with similar names' => 'new/A_Page_2.md; page'
    }
    assert_equal expected, clues.notes
    assert_match(/never in .* Answer NONE unless/, finder.clues("#{REPO}/blob/main/never.md").notes['git'])
    assert_empty finder.clues("#{REPO}/blob/main/zz.md").notes # We couldn't tell, and the name says nothing

    # Links that aren't to a file in a repository
    assert_equal ['our/tool', {}], [finder.clues("#{REPO}/old-issues").name, finder.clues("#{REPO}/old-issues").notes]
    ['https://docs.example.net/x', 'https://github.com/gone/x/blob/main/a-page.md'].each do |url|
      assert_equal [nil, {}, []], [finder.clues(url).name, finder.clues(url).notes, finder.clues(url).links]
    end
    assert_equal 'our/tool', finder.project_repo_name
    assert_nil finder({ REPO => nil }).project_repo_name
  end

  test 'too many similar names are no help' do
    paths = Array.new(11) { |n| "#{n}/tests" }
    assert_empty finder({}, github: { paths: paths }).clues("#{REPO}/tree/main/a/tests").notes
  end

  test 'we accept a site that the removing commit points to, but no more' do
    old = "#{REPO}/blob/main/a.md"
    links = %w[https://github.com/apache/airflow/releases https://airflow.example.com/docs/x https://web.archive.org/web/x]
    ok = %w[https://github.com/apache/airflow/tree/main/y https://airflow.example.com/y]
    refused = %w[https://github.com/apache/other/tree/main/y https://www2.example.com/y https://web.archive.org/web/y]
    finder = finder(same(*ok, *refused), github: { removed: { 'a.md' => commit }, links: links })
    ok.each { |url| assert_nil finder.problem(url, old), url }
    refused.each { |url| assert_equal "it isn't on a site we accept", finder.problem(url, old), url }
    ok.each { |url| assert_equal "it isn't on a site we accept", finder.problem(url, "#{REPO}/blob/main/b.md"), url }
    assert_equal "it isn't a specific page", finder.problem('https://airflow.example.com/', old)
  end

  test 'common changes to a site' do
    site = 'https://docs.example.net'
    {
      "#{site}/a/x.html" => "#{site}/a/x/", "#{site}/a/x.htm" => "#{site}/a/x", "#{site}/a/index.html" => "#{site}/a/",
      "#{site}/en/main/x" => "#{site}/en/latest/x", "#{site}/en/latest/x" => "#{site}/en/stable/x",
      'http://docs.example.net/x' => "#{site}/x"
    }.each { |old, new| assert_equal new, finder(same(new)).find(old)&.url, old }

    # Documentation that now has a version in its path
    assert_equal "#{site}/latest/a/x.html", finder(same("#{site}/latest/a/x.html")).find('http://docs.example.net/a/x.html')&.url
    rtd = 'https://tool.readthedocs.io'
    assert_equal "#{rtd}/en/latest/x", finder(same("#{rtd}/en/latest/x")).find("#{rtd}/x")&.url
    ["#{site}/1.8.0/x", "#{site}/en/v2/x", 'https://www.example.net/x'].each do |url|
      new = url.sub('.net/', '.net/latest/')
      assert_nil finder(same(new)).find(url), url
    end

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
    finder = finder(same(*ok, *refused))
    ok.each { |new| assert_nil finder.problem(new, old), new }
    refused.each { |new| assert_not_nil finder.problem(new, old), new }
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
      assert_equal why, finder(works).problem(new, 'https://docs.example.net/x')
    end
  end

  test "raw data can't replace a page for people, but can replace data" do
    page = 'https://app.swaggerhub.com/apis-docs/ayltai/hknews-backend/1.0.0/' # A real case
    refused = ->(type, old) { BrokenLinks::RawData.problem(type, old) }
    data = %w[
      application/json application/xml text/xml application/yaml text/x-yaml application/rss+xml application/vnd.oai.openapi+json
    ]
    pages = [nil, 'text/html', 'application/xhtml+xml', 'text/plain', 'text/csv', 'application/pdf']
    assert_equal(data, (data + pages).select { |type| refused.call(type, page) })
    data_urls = %w[
      https://a.example.net/x.json https://a.example.net/x.yml?raw=1 https://a.example.net/x?format=json https://api.example.net/x
    ]
    page_urls = [page, 'https://a.example.net/api/json-guide', 'https://a.example.net/x.json.html']
    assert_equal(page_urls, (data_urls + page_urls).select { |old| refused.call('application/json', old) })

    new = 'https://docs.example.net/y'
    finder = finder(same(new))
    assert_nil finder.problem(new, 'https://docs.example.net/x')
    checker = finder.instance_variable_get(:@checker)
    checker[new] = checker[new].with(content_type: 'application/json')
    assert_match(/\Ait's data for programs/, finder.problem(new, 'https://docs.example.net/x'))
  end

  test 'an unusable project URL allows nothing extra' do
    scope = BrokenLinks::Scope.new('https://exa mple.org:x/', nil, cited: ['https://exa mple.org:x/'])
    assert scope.exclude?('https://a.example.org/', 'https://b.example.net/')
  end
end
