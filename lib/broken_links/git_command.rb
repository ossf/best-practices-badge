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

    # A small hostile repository can have huge contents, so read no more than
    # this. The largest thing we need is a list of every file; 100 MB is
    # enough for about a million.
    MAX_OUTPUT_BYTES = 100.megabytes
    MAX_ERROR_BYTES = 10_000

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
    # @param protocol [String] e.g., "https"
    # @param timeout [Numeric] in seconds
    # @param max_file_bytes [Integer, nil] don't write a file larger than this
    # @return [String, nil] its output, nil if it failed or said too much
    # @raise [TooBig] if we gave max_file_bytes, and that seems to be why
    def self.run(*, protocol:, timeout:, max_file_bytes: nil)
      # Exceeding the limit would also dump core, which we don't want.
      limits = max_file_bytes ? { rlimit_fsize: max_file_bytes, rlimit_core: 0 } : {}
      output, errors, status = capture(
        ENVIRONMENT.merge('GIT_ALLOW_PROTOCOL' => protocol),
        'timeout', '--foreground', '--kill-after=10', timeout.to_s, 'git', '-c', 'credential.helper=', *, **limits
      )
      errors = 'its output was too long' if output.bytesize > MAX_OUTPUT_BYTES
      return output.force_encoding(Encoding::UTF_8).scrub if status.success? && output.bytesize <= MAX_OUTPUT_BYTES
      raise TooBig if max_file_bytes && errors.scrub.match?(TOO_BIG)

      warn "A git command failed or took too long: #{errors.scrub.squish.truncate(200)}"
    end

    # Like Open3.capture3, but with limits. When we stop reading, the pipe
    # closes, so the program ends the next time it writes.
    # @return [Array(String, String, Process::Status)]
    def self.capture(*, **)
      Open3.popen3(*, **) do |input, output, errors, waiter|
        input.close
        # Read both at once, or the program could wait forever for us to read
        # the other. Only a command-line script uses this.
        # rubocop:disable-next ThreadSafety/NewThread
        reader = Thread.new { errors.read(MAX_ERROR_BYTES).to_s.tap { IO.copy_stream(errors, File::NULL) } }
        text = output.read(MAX_OUTPUT_BYTES + 1) || +''
        output.close
        [text, reader.value, waiter.value]
      end
    end
    private_class_method :capture
  end
end
