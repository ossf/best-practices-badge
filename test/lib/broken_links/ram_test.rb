# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'

# Use classes in lib/ only inside methods and tests; see
# database_boot_retry_test.rb.
class BrokenLinksRamTest < ActiveSupport::TestCase
  setup { @directory = Rails.root.join("tmp/broken_links_ram_test_#{Process.pid}").to_s.tap { |d| FileUtils.mkdir_p(d) } }
  teardown { FileUtils.rm_rf(@directory) }

  test 'makes a private directory, and deletes it even after an error' do
    seen = nil
    assert_raises(Interrupt) do
      BrokenLinks::Ram.with_directory(parent: @directory) do |ram|
        seen = ram
        assert_equal [@directory, 0o700], [File.dirname(ram), File.stat(ram).mode & 0o777]
        File.write("#{ram}/file", 'x')
        raise Interrupt
      end
    end
    assert_not Dir.exist?(seen)
    assert_equal([nil], BrokenLinks::Ram.with_directory(parent: "#{@directory}/missing") { |ram| [ram] })
  end

  test 'knows if there is room' do
    needed = BrokenLinks::Ram::MIN_AVAILABLE_BYTES / 1024
    room = ->(number) { BrokenLinks::Ram.room?(meminfo: "MemFree: 1 kB\nMemAvailable:   #{number} kB\n") }
    assert_equal([true, false], [needed, needed - 1].map(&room))
    assert_includes [true, false], BrokenLinks::Ram.room?
  end

  # @param script [String] what a stand-in for compart does
  def of_compartment(script)
    command = "#{@directory}/compart"
    File.write(command, "#!/bin/sh\n#{script}\n")
    File.chmod(0o755, command)
    BrokenLinks::Ram.of_compartment(@directory, command: command)
  end

  test "asks compart where a compartment's RAM is" do
    script = 'case "$*" in policy) echo "  ephemeral  $E" ;; "path /dev/shm") echo "/dev/shm/${PWD##*/}" ;; *) exit 9 ;; esac'
    assert_equal "/dev/shm/#{File.basename(@directory)}", of_compartment("E=no; #{script}")
    assert_nil of_compartment("E=yes; #{script}")
    _out, errors =
      capture_io do
        assert_nil of_compartment('echo "no such thing" >&2; exit 1')
        assert_nil BrokenLinks::Ram.of_compartment(@directory, command: 'no-such-command-fd3b1c')
      end
    assert_match(/compart failed: no such thing\nCan't run compart: /, errors)
  end
end
