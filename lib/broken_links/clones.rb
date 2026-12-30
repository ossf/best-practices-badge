# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Our temporary clones of GitHub repositories.
  class Clones
    # On disk, don't let a hostile (or enormous) repository use more than this
    MAX_DISK_BYTES = 5.gigabytes

    # @param directory [String] where to put clones; we delete it
    # @param ram [String, nil] where to put them if they aren't huge. We
    #   delete it too. Others mustn't be able to write to its parent.
    # @param base [String] what goes before OWNER/REPO in a clone's URL
    # @param timeout [Numeric] seconds to allow for each Git command
    def initialize(directory, ram: nil, base: 'https://github.com/', timeout: 120)
      @directory = directory
      @ram = ram
      @base = base
      @timeout = timeout
      clear
    end

    # Delete them all.
    def clear
      FileUtils.rm_rf([@directory, @ram].compact)
      @clones = {}
    end

    # Clone a repository, if we haven't yet.
    # @param name [String] OWNER/REPO
    # @return [String, nil] the clone's directory, nil if we couldn't
    def directory(name)
      @clones.fetch(name) { @clones[name] = make_clone(name) }
    end

    # @return [String, nil] a Git command's output, nil if it failed
    def run(*, **)
      GitCommand.run(*, protocol: @base[/\A\w+/], timeout: @timeout, **)
    end

    private

    # @return [String, nil] see directory
    def clone_on_disk(name)
      clone_in(@directory, name, max_file_bytes: MAX_DISK_BYTES)
    rescue GitCommand::TooBig
      warn "#{name} is too big, so we'll do without it"
    end

    # Use RAM if we can. We learn that a repository is huge only by trying.
    # @return [String, nil] see directory
    def make_clone(name)
      return clone_on_disk(name) unless @ram && Ram.room?

      begin
        clone_in(@ram, name, max_file_bytes: Ram::MAX_FILE_BYTES)
      rescue GitCommand::TooBig
        warn "#{name} is too big for RAM, so we'll put it on disk"
        clone_on_disk(name)
      end
    end

    def clone_in(parent, name, **)
      directory = File.join(parent, name.tr('/', '_'))
      FileUtils.mkdir_p(parent)
      done =
        run('clone', '--quiet', '--bare', '--filter=blob:none', '--single-branch', '--no-tags', *GitCommand::CLONE_CONFIGURATION,
            "#{@base}#{name}", directory, **)
      directory if done
    end
  end
end
