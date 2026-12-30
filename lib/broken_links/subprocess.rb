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
    # We couldn't stop something, so it may still be changing files.
    class StillRunning < StandardError; end

    # @param command [Array<String>]
    # @param seconds [Numeric] how long to let it run
    # @param stop_seconds [Numeric] how long to let it clean up after that
    # @param options [Hash] see Process.spawn. We send errors to its output.
    # @return [Process::Status, nil] nil if we stopped it
    # @raise [SystemCallError] if we couldn't start it
    # @raise [StillRunning] if we couldn't stop it
    def self.run(command, seconds, stop_seconds, **)
      pid = Process.spawn(*command, in: File::NULL, err: %i[child out], **)
      Timeout.timeout(seconds) { Process.wait2(pid).last }
    rescue Timeout::Error
      stop(pid, stop_seconds)
      nil
    end

    # Ask the programs it started to stop. That lets it clean up, and then
    # stop too. If that takes too long, kill them all.
    # @raise [StillRunning] if any of them goes on anyway
    def self.stop(pid, stop_seconds)
      started = descendants(pid)
      signal('TERM', started.presence || [pid])
      begin
        Timeout.timeout(stop_seconds) { Process.wait(pid) }
      rescue Timeout::Error
        # Children first: once their parent ends, we can't find them.
        signal('KILL', (started | descendants(pid)).reverse + [pid])
        Process.wait(pid)
      end
      confirm_ended(started)
    end
    private_class_method :stop

    # A process that got our signal may need a moment to end.
    def self.confirm_ended(pids)
      left = pids
      20.times do
        left = left.select { |pid| running?(pid) }
        return if left.empty?

        sleep 0.1
      end
      raise StillRunning, "These are still running after we stopped them: #{left.join(' ')}"
    end
    private_class_method :confirm_ended

    # Signal each process that lets us. AppArmor protects some (e.g., it can
    # protect pasta, which compart uses) even from their own user. Those
    # normally end when what they're waiting for does.
    def self.signal(name, pids)
      pids.each do |pid|
        Process.kill(name, pid)
      rescue Errno::ESRCH, Errno::EPERM, Errno::EACCES
        next # It already ended, or we may not
      end
    end
    private_class_method :signal

    def self.running?(pid)
      Process.kill(0, pid)
      true
    rescue Errno::ESRCH
      false
    rescue Errno::EPERM, Errno::EACCES
      true
    end
    private_class_method :running?

    # What a process started, directly or not. Leave out any child of it
    # that has its own session, e.g., compart's log reviewer, which should go
    # on. Don't do that for what its children started: nono gives the AI its
    # own session.
    # @return [Array<Integer>] process IDs, parents before children
    def self.descendants(pid)
      output, _status = Open3.capture2('ps', '-e', '-o', 'pid=,ppid=,sid=')
      processes = output.lines.map { |line| line.split.map(&:to_i) }
      children =
        processes.reject { |_pid, parent, session| parent == pid && session != Process.getsid }
                 .group_by { |_pid, parent| parent }
      found = [pid]
      found.each { |parent| found.concat(children.fetch(parent, []).map(&:first)) }
      found.drop(1)
    end
    private_class_method :descendants
  end
end
