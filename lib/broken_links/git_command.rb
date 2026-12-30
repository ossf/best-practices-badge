# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Have our worker run Git on repositories that we don't trust.
  module GitCommand
    # A file would've been larger than we allowed, or there was no room.
    class TooBig < StandardError; end

    # What Git says then. If a limit stops the program that writes a clone's
    # main file, Git says only that the program (index-pack) failed.
    TOO_BIG = /index-pack|No space left|File too large/

    # A small hostile repository can have huge contents, so read no more than
    # this. The largest thing we need is a list of every file; 100 MB is
    # enough for about a million.
    MAX_OUTPUT_BYTES = 100.megabytes

    # Ignore the user's configuration, which could make Git run other programs
    # on what it reads (e.g., to check signatures), and never ask for a
    # password. If something asks anyway, "true" answers with nothing.
    ENVIRONMENT = {
      'GIT_CONFIG_GLOBAL' => File::NULL, 'GIT_CONFIG_NOSYSTEM' => '1',
      'GIT_TERMINAL_PROMPT' => '0', 'GIT_ASKPASS' => 'true', 'LC_ALL' => 'C'
    }.freeze

    # Each clone's own configuration, so it also applies to an AI's copy.
    # We soon delete these clones, so don't tidy them: Git gets files'
    # contents only when needed, in many small packs, and would combine them
    # all again and again, writing far more than it downloaded. For the same
    # reason, don't make sure that they'd survive a crash. Finding renames
    # needs files' contents, so do that only when asked. Don't load large files
    # into memory to compare them.
    CLONE_CONFIGURATION =
      %w[gc.auto=0 maintenance.auto=false core.fsync=none diff.renames=false core.bigFileThreshold=20m]
      .flat_map { |setting| ['--config', setting] }.freeze

    # We never check out their files, and we use no credentials and only the
    # protocol we expect.
    # @param worker [Worker]
    # @param protocol [String] e.g., "https"
    # @param timeout [Numeric] in seconds
    # @param max_file_bytes [Integer, nil] don't write a file larger than this
    # @return [String, nil] its output, nil if it failed or said too much
    # @raise [TooBig] if we gave max_file_bytes, and that seems to be why
    def self.run(worker, *, protocol:, timeout:, max_file_bytes: nil)
      request = {
        do: 'git', environment: ENVIRONMENT.merge('GIT_ALLOW_PROTOCOL' => protocol),
        command: ['timeout', '--foreground', '--kill-after=10', timeout.to_s, 'git', '-c', 'credential.helper=', *],
        max_output_bytes: MAX_OUTPUT_BYTES, max_file_bytes: max_file_bytes
      }
      # "timeout" should always stop Git before we stop the worker.
      output, too_long, errors, ok = worker.ask(request, timeout + 60).values_at('output', 'too_long', 'errors', 'ok')
      return output.to_s if ok && !too_long
      raise TooBig if max_file_bytes && TOO_BIG.match?(errors.to_s)

      warn "A git command failed or took too long: #{too_long ? 'its output was too long' : errors.to_s.squish.truncate(200)}"
    end
  end
end
