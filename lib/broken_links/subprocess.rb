# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'open3'

module BrokenLinks
  # Run a program that starts others, and really stop them all if it takes
  # too long. compart does that: if we stop only compart, the AI keeps
  # running, unseen.
  module Subprocess
    # @param command [Array<String>]
    # @param seconds [Numeric] how long to let it run
    # @param stop_seconds [Numeric] how long to let it clean up after that
    # @param options [Hash] see Process.spawn. We send errors to its output.
    # @return [Process::Status, nil] nil if we stopped it
    # @raise [SystemCallError] if we couldn't start it
    def self.run(command, seconds, stop_seconds, **)
      pid = Process.spawn(*command, in: File::NULL, err: %i[child out], **)
      Timeout.timeout(seconds) { Process.wait2(pid).last }
    rescue Timeout::Error
      stop(pid, stop_seconds)
      nil
    end

    # Ask the programs it started to stop. That lets it clean up, and then
    # stop too. If that takes too long, kill them all.
    def self.stop(pid, stop_seconds)
      signal('TERM', descendants(pid).presence || [pid])
      Timeout.timeout(stop_seconds) { Process.wait(pid) }
    rescue Timeout::Error
      signal('KILL', [pid, *descendants(pid)])
      Process.wait(pid)
    end
    private_class_method :stop

    def self.signal(name, pids)
      pids.each do |pid|
        Process.kill(name, pid)
      rescue Errno::ESRCH
        next # It already ended
      end
    end
    private_class_method :signal

    # What a process started, directly or not. Leave out anything that moved
    # to its own session, e.g., compart's log reviewer, which should go on.
    # @return [Array<Integer>] process IDs
    def self.descendants(pid)
      output, _status = Open3.capture2('ps', '-e', '-o', 'pid=,ppid=,sid=')
      processes = output.lines.map { |line| line.split.map(&:to_i) }
      children = processes.select { |_pid, _parent, session| session == Process.getsid }.group_by { |_pid, parent| parent }
      found = [pid]
      found.each { |parent| found.concat(children.fetch(parent, []).map(&:first)) }
      found.drop(1)
    end
    private_class_method :descendants
  end
end
