# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'
require 'minitest/mock'

# These run the real worker, but in place of compart they use a script. Use
# classes in lib/ only inside methods and tests; see
# database_boot_retry_test.rb.
class BrokenLinksWorkerTest < ActiveSupport::TestCase
  setup { @directory = Rails.root.join("tmp/broken_links_worker_test_#{Process.pid}").to_s.tap { |d| FileUtils.mkdir_p(d) } }
  teardown { FileUtils.rm_rf(@directory) }

  HTML = { do: 'text', html: '<nav>Menu</nav><p>Hello<b>there</b>' }.freeze

  # @param script [String] what a stand-in for "compart sh" does
  def fake_compart(script)
    "#{@directory}/compart".tap do |command|
      File.write(command, <<~SH)
        #!/bin/sh
        case "$1" in
          policy) echo 'ephemeral no' ;;
          path) echo '#{@directory}/ram' ;;
          sh) shift; #{script} ;;
        esac
      SH
      File.chmod(0o755, command)
    end
  end

  def open_worker(compart, &)
    BrokenLinks::Worker.open("#{@directory}/worker", compart: compart, &)
  end

  test 'one worker answers many requests, and then ends' do
    log = "#{@directory}/started"
    compart = fake_compart("echo started >> #{log}; echo 'Welcome!'; exec \"$@\"")
    open_worker(compart) do |worker|
      assert_not File.exist?(log) # We start it only if we need it
      2.times { assert_equal 'Hello there', worker.ask(HTML, 30)['text'] }
      assert_equal '/dev/shm/clones', worker.ram_clones
      assert_equal "#{@directory}/ram/clones/our_tool", worker.outside('/dev/shm/clones/our_tool')
      assert_equal "#{@directory}/worker/clones/our_tool", worker.outside('clones/our_tool')
    end
    assert_equal "started\n", File.read(log)
  end

  test 'without a compartment, it uses private RAM' do
    open_worker(nil) do |worker|
      assert_equal 'Hello there', worker.ask(HTML, 30)['text']
      assert_match(%r{\A/dev/shm/broken-links-[^/]+/clones\z}, worker.ram_clones) if File.directory?('/dev/shm')
    end
  end

  test 'if it fails, that request fails, and the next one starts another' do
    open_worker(nil) do |worker|
      sleeping = { do: 'git', environment: {}, command: %w[sleep 60], max_output_bytes: 9 }
      assert_raises(BrokenLinks::Worker::Failed) { worker.ask(sleeping, 1) }
      assert_equal 'Hello there', worker.ask(HTML, 30)['text']
      assert_raises(BrokenLinks::Worker::Failed) { worker.ask({ do: 'nonsense' }, 30) }
      _out, errors =
        capture_io do
          worker.ask(HTML, 30)
          worker.stub(:ask, ->(*) { raise BrokenLinks::Worker::Failed, 'odd' }) { worker.clear }
        end
      assert_equal "odd\n", errors
    end
  end

  test 'it may lie, but only in the right form' do
    ['{"id":9}', '[1]', '"x"', 'x', ''].each do |answer|
      open_worker(fake_compart("echo READY; read line; echo '#{answer}'; read line")) do |worker|
        assert_raises(BrokenLinks::Worker::Failed, answer) { worker.ask(HTML, 30) }
      end
    end
  end

  test "we don't go on if we can't start it or stop it" do
    ['exit 1', 'yes', 'sleep 60'].each do |script|
      stub_const(BrokenLinks::Worker, :START_SECONDS, 1) do
        error = assert_raises(BrokenLinks::Worker::Error, script) { open_worker(fake_compart(script)) { |worker| worker.ask(HTML, 30) } }
        assert_match(/compart sh true/, error.message)
      end
    end
    missing = BrokenLinks::Worker.new("#{@directory}/worker", launcher: ['no-such-command-fd3b1c'])
    assert_raises(BrokenLinks::Worker::Error) { missing.ask(HTML, 30) }

    stuck = ->(*) { raise BrokenLinks::Subprocess::StillRunning, 'stuck' }
    worker = BrokenLinks::Worker.new("#{@directory}/worker", launcher: [fake_compart('echo READY; exec sleep 3'), 'sh'])
    BrokenLinks::Subprocess.stub(:stop, stuck) { assert_raises(BrokenLinks::Worker::Error) { worker.ask(HTML, 0.5) } }
  end
end
