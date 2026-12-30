# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'open3'

module BrokenLinks
  # Run Git on repositories that we don't trust.
  module GitCommand
    # A file would've been larger than we allowed, or there was no room.
    class TooBig < StandardError; end

    # What Git says then. If a limit stops the program that writes a clone's
    # main file, Git says only that the program (index-pack) failed.
    TOO_BIG = /index-pack|No space left|File too large/

    # Each clone's own configuration, so it also applies to an AI's copy.
    # We soon delete these clones, so don't tidy them: Git gets files'
    # contents only when needed, in many small packs, and would combine them
    # all again and again, writing far more than it downloaded. For the same
    # reason, don't make sure that they'd survive a crash. Finding renames
    # needs files' contents, so do that only when asked.
    CLONE_CONFIGURATION =
      %w[gc.auto=0 maintenance.auto=false core.fsync=none diff.renames=false].flat_map { |setting| ['--config', setting] }.freeze

    # We never check out their files, and we use no credentials and only the
    # protocol we expect.
    # @param protocol [String] e.g., "https"
    # @param timeout [Numeric] in seconds
    # @param max_file_bytes [Integer, nil] don't write a file larger than this
    # @return [String, nil] its output, nil if it failed
    # @raise [TooBig] if we gave max_file_bytes, and that seems to be why
    def self.run(*, protocol:, timeout:, max_file_bytes: nil)
      environment = { 'GIT_TERMINAL_PROMPT' => '0', 'GIT_ALLOW_PROTOCOL' => protocol, 'LC_ALL' => 'C' }
      # Exceeding the limit would also dump core, which we don't want.
      limits = max_file_bytes ? { rlimit_fsize: max_file_bytes, rlimit_core: 0 } : {}
      output, errors, status = Open3.capture3(
        environment, 'timeout', '--foreground', '--kill-after=10', timeout.to_s, 'git', '-c', 'credential.helper=', *, **limits
      )
      return output.force_encoding(Encoding::UTF_8).scrub if status.success?
      raise TooBig if max_file_bytes && errors.scrub.match?(TOO_BIG)

      warn "A git command failed or took too long: #{errors.scrub.squish.truncate(200)}"
    end
  end
end
