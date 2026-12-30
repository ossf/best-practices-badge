# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'open3'

module BrokenLinks
  # Where to put temporary files in RAM, so we don't wear out storage.
  module Ram
    DIRECTORY = '/dev/shm'

    # Put a clone on disk instead if one of its files would be larger than
    # this. Nearly all of a clone is in one file.
    MAX_FILE_BYTES = 400.megabytes

    # Don't start a clone in RAM with less than this available. If we used it
    # all, Linux would swap, which also writes to storage.
    MIN_AVAILABLE_BYTES = 3 * MAX_FILE_BYTES

    # Run a block with a new private directory in RAM, and then delete it.
    # Don't let the AI see it: it could change a clone's configuration, which
    # can make our Git run any command.
    # @yieldparam directory [String, nil] nil if there's no such RAM
    # @return what the block returns
    def self.with_directory(parent: DIRECTORY, &)
      return yield(nil) unless File.directory?(parent)

      Dir.mktmpdir('broken-links-', parent, &)
    end

    # @return [Boolean] true if there's room for another clone
    def self.room?(meminfo: File.read('/proc/meminfo'))
      meminfo[/^MemAvailable:\s+(\d+) kB$/, 1].to_i.kilobytes >= MIN_AVAILABLE_BYTES
    end

    # Each compartment has its own DIRECTORY, which is really a directory
    # in ours.
    # @param workspace [String] the compartment's workspace
    # @return [String, nil] where its DIRECTORY is outside it, nil if it
    #   doesn't have one that we can use
    def self.of_compartment(workspace, command: 'compart')
      # If it's ephemeral, each session has a new one that we can't reach.
      policy = output(workspace, command, 'policy')
      return if policy.nil? || policy.match?(/^\s*ephemeral\s+yes\b/)

      output(workspace, command, 'path', DIRECTORY)&.chomp
    end

    def self.output(workspace, *)
      output, errors, status = Open3.capture3(*, chdir: workspace, stdin_data: '')
      return output if status.success?

      warn "compart failed: #{errors.scrub.squish.truncate(200)}"
    rescue Errno::ENOENT => e
      warn "Can't run compart: #{e.message}"
    end
    private_class_method :output
  end
end
