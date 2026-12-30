# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Our temporary clones of GitHub repositories. Our worker makes them, and
  # its name for a clone's directory can differ from ours; see Worker#outside.
  class Clones
    # On disk, don't let a hostile (or enormous) repository use more than this
    MAX_DISK_BYTES = 5.gigabytes

    # @param worker [Worker]
    # @param base [String] what goes before OWNER/REPO in a clone's URL
    # @param timeout [Numeric] seconds to allow for each Git command
    def initialize(worker, base: 'https://github.com/', timeout: 120)
      @worker = worker
      @base = base
      @timeout = timeout
      @clones = {}
    end

    # Delete them all.
    def clear
      @worker.clear
      @clones = {}
    end

    # Clone a repository, if we haven't yet.
    # @param name [String] OWNER/REPO
    # @return [String, nil] what the worker calls the clone's directory, nil
    #   if we couldn't
    def directory(name)
      @clones.fetch(name) { @clones[name] = make_clone(name) }
    end

    # @return [String, nil] a Git command's output, nil if it failed
    def run(*, **)
      GitCommand.run(@worker, *, protocol: @base[/\A\w+/], timeout: @timeout, **)
    end

    private

    # @return [String, nil] see directory
    def clone_on_disk(name)
      clone_in(Worker::CLONES, name, max_file_bytes: MAX_DISK_BYTES)
    rescue GitCommand::TooBig
      warn "#{name} is too big, so we'll do without it"
    end

    # Use RAM if we can. We learn that a repository is huge only by trying.
    # @return [String, nil] see directory
    def make_clone(name)
      return clone_on_disk(name) unless @worker.ram_clones && Ram.room?

      begin
        clone_in(@worker.ram_clones, name, max_file_bytes: Ram::MAX_FILE_BYTES)
      rescue GitCommand::TooBig
        warn "#{name} is too big for RAM, so we'll put it on disk"
        clone_on_disk(name)
      end
    end

    def clone_in(parent, name, **)
      directory = File.join(parent, name.tr('/', '_'))
      done =
        run('clone', '--quiet', '--bare', '--filter=blob:none', '--single-branch', '--no-tags', *GitCommand::CLONE_CONFIGURATION,
            "#{@base}#{name}", directory, **)
      directory if done
    end
  end
end
