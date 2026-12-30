# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Copy a clone from our worker's compartment to the AI's. We do this
  # outside both, so a hijacked worker could try to trick us into giving the
  # AI our own files, by putting symbolic links in the clone, even while we
  # copy it. So we never follow one.
  #
  # We copy instead of making hard links, so the AI can't change our clones.
  # They're normally in RAM, so this doesn't wear out storage.
  module SharedClone
    # Don't share a clone larger than this; the AI can do without it.
    MAX_BYTES = 500.megabytes
    PARTS = %w[HEAD config objects packed-refs refs].freeze
    # Without NONBLOCK, opening a named pipe would wait forever.
    SAFELY = File::RDONLY | File::NOFOLLOW | File::NONBLOCK

    # @param clone [String] its directory
    # @return [Boolean] true if it's small enough to share
    def self.small?(clone)
      Dir.glob("#{clone}/**/*").sum { |file| File.lstat(file).size } <= MAX_BYTES
    end

    # @param clone [String] its directory
    # @param to [String] a directory to make
    # @raise [Worker::Failed] if it has something that no clone does
    def self.copy(clone, to)
      copy_directory(clone, to, MAX_BYTES, PARTS)
    rescue Errno::ELOOP, Errno::ENOTDIR, Errno::ENOENT, Errno::ENXIO, Errno::EMFILE => e
      raise Worker::Failed, "A clone is odd, so we won't share it: #{e.message}"
    end

    # @param left [Integer] how many bytes we may still copy
    # @return [Integer] how many are left after that
    def self.copy_directory(from, to, left, names = nil)
      File.open(from, SAFELY) do |directory|
        raise Worker::Failed, "A clone has something that isn't a directory" unless directory.stat.directory?

        # This names the directory that we opened, even if something else has
        # its old name now.
        opened = "/proc/self/fd/#{directory.fileno}"
        FileUtils.mkdir(to)
        found = Dir.children(opened)
        (names ? found & names : found).each do |name|
          copy = File.lstat("#{opened}/#{name}").directory? ? :copy_directory : :copy_file
          left = __send__(copy, "#{opened}/#{name}", "#{to}/#{name}", left)
        end
      end
      left
    end
    private_class_method :copy_directory

    def self.copy_file(from, to, left)
      File.open(from, SAFELY) do |file|
        raise Worker::Failed, "A clone has something that isn't a file" unless file.stat.file?

        left -= IO.copy_stream(file, to, left + 1)
      end
      raise Worker::Failed, 'A clone grew too large to share' if left.negative?

      left
    end
    private_class_method :copy_file
  end
end
