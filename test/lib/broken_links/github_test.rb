# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'
require 'minitest/mock'

# These clone a small local repository with the real "git". Use classes in
# lib/ only inside methods and tests; see database_boot_retry_test.rb.
# rubocop:disable-next Metrics/ClassLength
class BrokenLinksGithubTest < ActiveSupport::TestCase
  NAME = 'our/tool'

  setup do
    @directory = Rails.root.join("tmp/broken_links_github_test_#{Process.pid}").to_s
    @source = "#{@directory}/#{NAME}"
    FileUtils.mkdir_p(@source)
    git('init', '--quiet', '--initial-branch=2.12')
    git('config', 'uploadpack.allowFilter', 'true')
    git('config', 'uploadpack.allowAnySHA1InWant', 'true')
  end

  teardown do
    @worker&.stop
    FileUtils.rm_rf(@directory)
  end

  # The real one, but not in a compartment
  def worker
    @worker ||= BrokenLinks::Worker.new("#{@directory}/worker", ram: "#{@directory}/ram")
  end

  def git(*)
    identity = ['-c', 'user.name=Test', '-c', 'user.email=test@example.org', '-c', 'commit.gpgSign=false']
    assert system('git', '-C', @source, *identity, *), 'git failed'
  end

  # @param files [Hash{String=>String, nil}] path => content, nil to delete
  def commit(message, files)
    files.each do |path, content|
      file = "#{@source}/#{path}"
      FileUtils.mkdir_p(File.dirname(file))
      content ? File.write(file, content) : FileUtils.rm(file)
    end
    git('add', '--all')
    git('commit', '--quiet', '--no-verify', '-m', message)
  end

  def github(**)
    BrokenLinks::Github.new(worker, base: "file://#{@directory}/", **)
  end

  def text(name)
    Array.new(20) { |n| "#{name} line #{n}\n" }.join
  end

  test 'follows only renames we can be sure of' do
    a, b, c, d, e = %w[a b c d e].map { |name| text(name) }
    commit('Start', 'CONDUCT.md' => a, 'x/cfg.cjs' => b, 'reqs.txt' => c, 'setup.py' => d, 'gone.md' => e, 'é [x].md' => text('f'),
                    'old/p/1' => text('1'), 'old/p/2' => text('2'), 'one/q' => text('q'),
                    'split/1' => text('s1'), 'split/2' => text('s2'))
    commit('Move', 'CONDUCT.md' => nil, 'mid.md' => a, 'x/cfg.cjs' => nil, 'x/cfg.mjs' => "#{b}more\n",
                   'reqs.txt' => nil, 'reqs_test.txt' => c, 'setup.py' => nil, 'pyproject.toml' => "#{d}more\n",
                   'é [x].md' => nil, 'docs/é.md' => text('f'),
                   'old/p/1' => nil, 'old/p/2' => nil, 'new/r/1' => text('1'), 'new/r/2' => text('2'),
                   'one/q' => nil, 'two/q' => text('q'),
                   'split/1' => nil, 'split/2' => nil, 's/1' => text('s1'), 't/2' => text('s2'))
    commit("Remove gone.md\n\nSee mid.md.", 'gone.md' => nil)
    commit('Move again', 'mid.md' => nil, 'docs/behave.md' => a)

    github = github()
    expected = {
      'CONDUCT.md' => 'docs/behave.md', 'x/cfg.cjs' => 'x/cfg.mjs', 'é [x].md' => 'docs/é.md', 'old/p' => 'new/r',
      'old' => nil, 'reqs.txt' => nil, 'setup.py' => nil, 'one' => nil, 'split' => nil, 'gone.md' => nil, 'never.md' => nil
    }
    assert_equal(expected, expected.keys.index_with { |path| github.renamed_path(NAME, path) })
    assert_equal %w[blob tree], github.paths(NAME).values_at('docs/behave.md', 'docs')

    removed = github.removed_by(NAME, 'gone.md')
    assert_equal ["Remove gone.md\n\nSee mid.md.", [['D', 'gone.md']]], [removed.message, removed.files]
    assert_match(/\A\d{4}-\d\d-\d\d\z/, removed.date)
    assert_includes github.removed_by(NAME, 'split').facts.values.last, 'R split/1 to s/1; R split/2 to t/2'
    assert_nil github.removed_by(NAME, 'never.md')
    assert_nil github.removed_by(NAME, 'CONDUCT.md')

    # The default branch is a version, so don't name it.
    assert_equal 'https://github.com/our/tool/blob/HEAD/docs/a%20b', github.file_url(NAME, 'blob', 'docs/a b')
    github.clear
    assert_empty Dir.glob("#{@directory}/{ram,worker}/clones")
  end

  test 'finds the links that a commit added, and paths that were never there' do
    commit('Start', 'a.md' => 'https://removed.example.org/ x', 'b.md' => "https://already.example.org/there\n")
    commit("Move a\n\nTo https://message.example.org.\n", 'a.md' => nil, 'b.md' => <<~TEXT, 'c.md' => '+++ https://new.example.org/c')
      https://already.example.org/there
      See [it](https://added.example.org/x_(y)) or <https://added.example.org/z?a=1#b>|https://other@example.net/
    TEXT
    github = github()
    expected = %w[
      https://message.example.org https://added.example.org/x_ https://added.example.org/z?a=1#b https://other https://new.example.org/c
    ]
    assert_equal expected, github.added_links(NAME, github.removed_by(NAME, 'a.md'))
    assert_equal([true, false, false], %w[never.md a.md b.md].map { |path| github.never_there?(NAME, path) })
  end

  test 'knows what a removed file last said' do
    commit('Start', 'a.md' => 'Old', 'b.md' => 'B')
    commit('Change', 'a.md' => "Moved to https://new.example.org/a.\n")
    commit('Remove', 'a.md' => nil)
    github = github()
    removed = github.removed_by(NAME, 'a.md')
    assert_equal "Moved to https://new.example.org/a.\n", github.last_text(NAME, removed, 'a.md')
    assert_nil github.last_text(NAME, removed, 'b.md')
    settings =
      %w[gc.auto maintenance.auto core.fsync diff.renames].map do |name|
        `git --git-dir=#{github.shared_clone(NAME)} config --local #{name}`.chomp
      end
    assert_equal %w[0 false none false], settings
  end

  test 'a small hostile repository cannot use up our memory' do
    commit('Start', 'big' => "https://example.org/ x\n" * 200_000)
    run = -> { BrokenLinks::GitCommand.run(worker, '-C', @source, 'show', 'HEAD', protocol: 'file', timeout: 60) }
    assert_operator run.call.size, :>, 4_000_000
    stub_const(BrokenLinks::GitCommand, :MAX_OUTPUT_BYTES, 1_000_000) do
      _out, errors = capture_io { assert_nil run.call }
      assert_match(/its output was too long/, errors)
    end
  end

  test 'a repository that is too big even for the disk is as if it were not there' do
    commit('Start', 'big' => Random.new(1).bytes(150_000).unpack1('H*'))
    git('config', 'uploadpack.allowFilter', 'false')
    stub_const(BrokenLinks::Clones, :MAX_DISK_BYTES, 50_000) do
      _out, errors = capture_io { BrokenLinks::Ram.stub(:room?, false) { assert_nil github.clone(NAME) } }
      assert_includes errors, 'our/tool is too big'
    end
  end

  test "Git ignores the user's configuration" do
    commit('Start', 'a.md' => 'A')
    File.write("#{@directory}/config", "[alias]\n  hello = !echo hello\n[log]\n  showSignature = true\n")
    old = ENV.fetch('GIT_CONFIG_GLOBAL', nil)
    ENV['GIT_CONFIG_GLOBAL'] = "#{@directory}/config"
    _out, errors = capture_io { assert_nil BrokenLinks::GitCommand.run(worker, 'hello', protocol: 'file', timeout: 60) }
    assert_match(/'hello' is not a git command/, errors)
  ensure
    ENV['GIT_CONFIG_GLOBAL'] = old
  end

  test 'gives up on files that are renamed endlessly' do
    7.times { |n| commit("Move #{n}", { "#{n}.md" => text('a') }.merge(n.zero? ? {} : { "#{n - 1}.md" => nil })) }
    assert_nil github.renamed_path(NAME, '0.md')
    assert_equal '6.md', github.renamed_path(NAME, '3.md')
  end

  test 'names a usual default branch' do
    git('checkout', '--quiet', '-b', 'main')
    commit('Start', 'a' => 'a')
    assert_equal 'https://github.com/our/tool/tree/main/a', github.file_url(NAME, 'tree', 'a')
  end

  test 'puts clones in RAM, unless they are huge or there is no room' do
    commit('Start', 'a.md' => 'A', 'big' => Random.new(1).bytes(150_000).unpack1('H*'))
    git('config', 'uploadpack.allowFilter', 'false') # So a clone has contents, and is big
    where =
      lambda do |room, max|
        BrokenLinks::Ram.stub(:room?, room) do
          stub_const(BrokenLinks::Ram, :MAX_FILE_BYTES, max) do
            github = github()
            directory = github.shared_clone(NAME)
            assert_equal %w[a.md big], github.paths(NAME).keys
            github.clear
            assert_not Dir.exist?(directory)
            File.dirname(directory).delete_prefix("#{@directory}/")
          end
        end
      end
    assert_equal 'ram/clones', where.call(true, 10_000_000)
    assert_equal 'worker/clones', where.call(false, 10_000_000)
    _out, errors = capture_io { assert_equal 'worker/clones', where.call(true, 100_000) }
    assert_includes errors, 'our/tool is too big for RAM'

    # If it isn't there, we don't try again
    _out, errors = capture_io { BrokenLinks::Ram.stub(:room?, true) { assert_nil github.clone('our/missing') } }
    assert_equal 1, errors.lines.size
  end

  test 'if it cannot clone, it knows nothing' do
    github = github()
    _out, errors =
      capture_io do
      assert_empty github.paths('our/missing')
      assert_nil github.renamed_path('our/missing', 'a')
      assert_nil github.removed_by('our/missing', 'a')
      assert_not github.never_there?('our/missing', 'a')
    end
    assert_equal 1, errors.scan('A git command failed').size
  end
end
