# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'
require 'minitest/mock'

# rubocop:disable-next Metrics/ClassLength
class BrokenLinksRunTest < ActiveSupport::TestCase
  # Name classes in lib/ only inside methods and tests, so they load in the
  # process that runs the tests and coverage counts their load-time lines
  # (see database_boot_retry_test.rb).
  TODAY = Date.new(2026, 12, 30)
  OLD = 'https://docs.example.net/x.html'
  NEW = 'https://docs.example.net/x/'
  SILENT = 'https://silent.example.net/y'

  # Stands in for a site
  class FakeSite
    attr_reader :requests

    def initialize(projects)
      @projects = projects
      @requests = []
    end

    def badged_projects = @projects.each

    def project(id) = @projects.find { |project| project['id'] == id }

    def replace_links(changes)
      @requests << changes
      changes.map { |change| "CHANGED: #{change.first}" }
    end
  end

  # Stands in for the network
  def fake_checker(answers, network_ok: true)
    missing = ->(url) { answer(status: :fail, final_url: url, not_there: true) }
    BrokenLinks::Checker.new.tap do |checker|
      checker.define_singleton_method(:[]) { |url| answers[url] || missing.call(url) }
      checker.define_singleton_method(:network_ok?) { network_ok }
    end
  end

  def answer(**)
    BrokenLinks::Checker::Answer.new(**)
  end

  setup { @directory = Rails.root.join("tmp/broken_links_test_#{Process.pid}").to_s.tap { |d| FileUtils.mkdir_p(d) } }
  teardown { FileUtils.rm_rf(@directory) }

  def file(name) = File.join(@directory, name)

  def project(id, **fields)
    {
      'id' => id, 'name' => 'Tool', 'repo_url' => 'https://github.com/our/tool', 'homepage_url' => 'https://tool.example.org/',
      'contribution_status' => 'Met', 'contribution_justification' => "See #{OLD}#how.",
      'crypto_published_status' => 'N/A', 'crypto_published_justification' => "None, see #{OLD}"
    }.merge(fields.stringify_keys)
  end

  def default_checker
    fake_checker(
      {
        NEW => answer(status: :ok, final_url: NEW, not_there: false),
        SILENT => answer(status: :fail, final_url: SILENT, not_there: false),
        'https://github.com/our/tool' => answer(status: :ok, final_url: '', not_there: false)
      }
    )
  end

  def run_it(site, today: TODAY, checker: default_checker, call: {}, **)
    out = StringIO.new
    state = BrokenLinks::State.new(file('state.json'), today: today)
    run =
      BrokenLinks::Run.new(
        site: site, state: state, proposals: BrokenLinks::ChangeFile.new(file('proposals.tsv')),
        refused: BrokenLinks::ChangeFile.new(file('refused.tsv')), checker: checker,
        github: BrokenLinks::Github.new(file('clones')), out: out, **
      )
    [run.call(**call), out.string]
  end

  test 'by default it only proposes changes, and then moves on' do
    site = FakeSite.new([project(5), project(6)])
    counts, output = run_it(site, call: { limit: 1 })
    assert_equal({ projects: 1, broken: 2, replaced: 1 }, counts)
    assert_includes output, "In project 5 contribution_justification change #{OLD}#how to #{NEW}#how ("
    assert_includes output, "In project 5 crypto_published_justification change #{OLD} to #{NEW} ("
    assert_includes output, 'https://tool.example.org/ is its homepage_url, so its owner must fix it'
    assert_empty site.requests

    expected = [
      [5, 'contribution_justification', "#{OLD}#how", "#{NEW}#how"], [5, 'crypto_published_justification', OLD, NEW]
    ]
    assert_equal expected, BrokenLinks::ChangeFile.read(file('proposals.tsv'))

    _counts, output = run_it(site)
    assert_no_match(/^Project 5/, output)
    assert_match(/^Project 6/, output)
    assert_match(/^Project 5/, run_it(site, call: { ids: [5] }).last)
    assert_match(/^Project 5/, run_it(site, today: TODAY + 30).last)
  end

  test 'it makes the changes if asked' do
    site = FakeSite.new([project(5)])
    _counts, output = run_it(site, apply: true)
    assert_equal 1, site.requests.size
    assert_includes output, '  CHANGED: 5'
  end

  test 'a site that gives no answer must fail on two days' do
    site = FakeSite.new([project(5, contribution_justification: SILENT, crypto_published_justification: '')])
    assert_includes run_it(site).last, "#{SILENT} didn't answer; we'll try again another day"
    assert_empty run_it(site).last # Already tried today
    assert_includes run_it(site, today: TODAY + 1).last, "#{SILENT}: no replacement found"
  end

  test 'it asks the AI once for what the rules cannot fix' do
    broken = 'https://docs.example.net/gone'
    site = FakeSite.new([project(5, contribution_justification: broken, crypto_published_justification: '')])
    questions = []
    ai = Object.new
    ai.define_singleton_method(:suggest) do |facts, **|
      questions << facts
      NEW
    end
    2.times do
      _counts, output = run_it(site, ai: ai, call: { ids: [5] })
      assert_includes output, "change #{broken} to #{NEW} (found by AI)"
    end
    assert_equal 1, questions.size
    assert_equal [broken, broken, 'Met'], questions.first.values_at('Broken URL', 'Reason for the answer', 'Answer')
    assert_match(/contribut/i, questions.first['Question'])
  end

  test 'it records what it refused' do
    broken = 'https://docs.example.net/gone'
    site = FakeSite.new([project(5, contribution_justification: "#{broken}#a", crypto_published_justification: '')])
    ai = Object.new
    ai.define_singleton_method(:suggest) { |*, **| 'https://evil.example.com/y' }
    _counts, output = run_it(site, ai: ai, apply: true)
    why = "it isn't on a site we accept"
    assert_includes output, "#{broken}: no replacement found; the AI suggested https://evil.example.com/y, but #{why}"
    expected = [
      %w[project field old new reason],
      ['5', 'contribution_justification', "#{broken}#a", 'https://evil.example.com/y', why]
    ]
    assert_equal expected, CSV.read(file('refused.tsv'), col_sep: "\t")
    assert_equal 1, CSV.read(file('proposals.tsv'), col_sep: "\t").size
    assert_empty site.requests
  end

  test 'it stops if our own network has a problem' do
    checker = fake_checker({}, network_ok: false)
    assert_raises(BrokenLinks::Site::Error) { run_it(FakeSite.new([]), checker: checker) }
  end

  test 'the AI runs in its own directory, and we distrust its answer' do
    ask =
      lambda do |script, **options|
        BrokenLinks::Ai.new(file('ai'), command: ['sh', '-c', script], **options).suggest({ 'Broken URL' => "https://x.org\n" })
      end
    assert_equal NEW, ask.call("echo '#{NEW}' > answer.txt")
    assert_nil ask.call('echo NONE > answer.txt')
    assert_nil ask.call("echo 'I think #{NEW}' > answer.txt")
    assert_nil ask.call('ln -s /etc/passwd answer.txt')
    assert_nil ask.call('true')
    # The prompt is the argument after the command
    assert_nil ask.call('echo "$0" > prompt.txt')
    assert_includes File.read(file('ai/prompt.txt')), "\nBroken URL: https://x.org\n"

    assert_nil ask.call('exec sleep 60', timeout: 0.1)
    assert_nil ask.call("trap '' TERM; while :; do sleep 0.1; done", timeout: 1, stop_seconds: 0.1)
    assert_raises(BrokenLinks::Ai::Error) { ask.call('exit 3') }

    # It can't make our log overwrite other files
    File.write(file('precious'), 'ours')
    2.times { ask.call('echo hello; ln -sf ../precious log.txt') }
    assert_equal 'ours', File.read(file('precious'))
    assert_match(/^=== https:.*^hello$.*^=== https:.*^hello$/m, File.read(file('ai.log')))
    assert_includes File.read(file('ai.log')), 'took too long'
    missing = BrokenLinks::Ai.new(file('ai'), command: ['no-such-command-fd3b1c'])
    assert_raises(BrokenLinks::Ai::Error) { missing.suggest({}) }
  end

  test 'the AI shares a clone, without writing its objects twice or changing our configuration' do
    clone = file('clone')
    FileUtils.mkdir_p("#{clone}/objects/pack")
    File.write("#{clone}/config", 'ours')
    File.write("#{clone}/objects/pack/p", 'big')
    script = 'cp repo.git/config seen.txt; echo theirs > repo.git/config; test repo.git/objects/pack/p -ef ../clone/objects/pack/p'
    ai = BrokenLinks::Ai.new(file('ai'), command: ['sh', '-c', script])
    ai.suggest({}, clone: clone) # It raises an error if the last command fails
    assert_equal(%w[ours ours], [file('ai/seen.txt'), "#{clone}/config"].map { |name| File.read(name) })

    # Removing the AI's version leaves ours alone
    assert_not File.exist?(file('ai/repo.git'))
    assert_path_exists "#{clone}/objects/pack/p"

    FileUtils.stub(:cp_lr, ->(*) { raise Errno::EXDEV }) do
      assert_raises(BrokenLinks::Ai::Error) { ai.suggest({}, clone: clone) }
    end
  end

  test 'checker remembers how links failed' do
    stub_link_check_dns('a.example.org', 'b.example.org', 'github.com', 'www.google.com')
    gone = 'https://a.example.org/gone'
    silent = 'https://b.example.org/silent'
    moved = 'https://a.example.org/moved'
    stub_request(:get, gone).to_return(status: 404)
    stub_request(:get, silent).to_timeout
    stub_request(:get, moved).to_return(status: 302, headers: { 'Location' => '/new' })
    stub_request(:get, 'https://a.example.org/new').to_return(status: 200)
    checker = BrokenLinks::Checker.new
    assert_equal [gone, silent], checker.failures([gone, moved, silent])
    assert_equal [true, false], [checker[gone].not_there, checker[silent].not_there]
    assert_equal 'https://a.example.org/new', checker[moved].final_url
    assert_not_requested :get, 'https://www.google.com/'

    ProjectLinkChecking::LINK_CANARY_URLS.each { |url| stub_request(:get, url).to_return(status: 200) }
    assert_predicate checker, :network_ok?
  ensure
    %w[a.example.org b.example.org github.com www.google.com].each { |host| Rails.cache.delete("dns:#{host}") }
  end

  test 'site: reads projects by level and sends changes to Heroku' do
    site = BrokenLinks::Site.new('staging', pause: 0)
    stub_request(:get, %r{\Ahttps://staging\.bestpractices\.dev/en/projects\.json}).to_return(body: '[]')
    stub_request(:get, /gteq=300.*page=1&/).to_return(body: '[{"id":1},{"id":2}]')
    stub_request(:get, /gteq=100.*page=1&/).to_return(body: '[{"id":3}]')
    assert_equal [1, 2, 3], site.badged_projects.pluck('id')
    stub_request(:get, 'https://staging.bestpractices.dev/projects/9.json').to_return(body: '{"id":9}')
    assert_equal 9, site.project(9)['id']
    stub_request(:get, 'https://staging.bestpractices.dev/projects/8.json').to_return(status: 404)
    assert_raises(BrokenLinks::Site::Error) { site.project(8) }
    assert_raises(ArgumentError) { BrokenLinks::Site.new('elsewhere') }

    commands = []
    success = true
    results = [2, 1, 2, 0]
    run =
      lambda do |*command|
        commands << command
        ["noise\r\n#{"CHANGED: x\r\n" * results.shift}", Struct.new(:success?).new(success)]
      end
    # One request per project, even if a human reordered the file
    changes = [[7, 'f', 'old1', 'new1'], [8, 'f', 'old', 'new'], [7, 'g', 'old2', 'new2']]
    Open3.stub(:capture2e, run) do
      assert_equal ['CHANGED: x'] * 3, site.replace_links(changes)
      success = false
      assert_raises(BrokenLinks::Site::Error) { site.replace_links(changes) }
      success = true # But it didn't tell us about every change
      assert_raises(BrokenLinks::Site::Error) { site.replace_links(changes) }
    end
    assert_equal 'staging-bestpractices', commands.first[1]
    sent = commands.first(2).map { |c| JSON.parse(Base64.urlsafe_decode64(c.last.delete_prefix('EDITS='))) }
    assert_equal [
      { 'project' => 7, 'edits' => [%w[f old1 new1], %w[g old2 new2]] }, { 'project' => 8, 'edits' => [%w[f old new]] }
    ], sent
  end

  # Stands in for Heroku: a shell on a real terminal
  FAKE_HEROKU = <<~'RUBY'
    #!/usr/bin/env ruby
    require 'pty'
    puts "SECRET='it'\"'\"'s a secret'" if ARGV.first == 'config'
    exit unless ARGV.first == 'ps:exec'

    sent = $stdin.read
    sent = sent.sub(/\n\.\n\z/, "x\n.\n") if ENV['DAMAGE']
    PTY.spawn('bash', '--norc', '-i') do |output, input, _pid|
      Thread.new { input.write(sent) }
      loop { $stdout.write(output.readpartial(4096)) }
    rescue EOFError, Errno::EIO
      exit
    end
  RUBY

  def heroku_run(*, environment: {})
    FileUtils.mkdir_p(file('bin'))
    File.write(file('bin/heroku'), FAKE_HEROKU)
    File.chmod(0o755, file('bin/heroku'))
    environment = environment.merge('PATH' => "#{file('bin')}:#{ENV.fetch('PATH')}")
    output, status = Open3.capture2e(environment, Rails.root.join('script/heroku_run').to_s, 'app', *)
    [output.delete("\r"), status.exitstatus]
  end

  test 'heroku_run sends long commands whole, or not at all' do
    script = 'echo "${#1} $2 ${#SECRET}"; exit 3'
    long = 'x' * 50_000
    assert_equal ["50000 it's $HOME! 13\nErrorcode: 3\n", 3], heroku_run('sh', '-c', script, 'sh', long, "it's $HOME!")
    output, status = heroku_run('echo', 'hello', environment: { 'DAMAGE' => 'yes' })
    assert_equal 1, status
    assert_match(/did not run it/, output)
    assert_no_match(/hello|secret/, output)
  end
end
