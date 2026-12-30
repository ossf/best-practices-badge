# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # How to run script/broken_links_worker.rb. We give Ruby the program itself,
  # not its name, because its compartment can't see our files.
  module WorkerProgram
    PROGRAM = Rails.root.join('script/broken_links_worker.rb').read.freeze

    # @param directories [Array<String>] where it may put clones
    # @return [Array<String>]
    def self.command(directories)
      # Use exactly the versions of Nokogiri, and what it needs, that we use.
      names = ['nokogiri', *Gem.loaded_specs['nokogiri'].runtime_dependencies.map(&:name)]
      paths = Gem.loaded_specs.values_at(*names).compact.flat_map(&:full_require_paths)
      [RbConfig.ruby, '-E', 'UTF-8', *paths.flat_map { |path| ['-I', path] }, '-e', PROGRAM, *directories]
    end

    # @param command [Array<String>] the program and its arguments; with more
    #   than one, no shell reads them
    # @param workspace [String] where to run it
    # @param log [String] where to put its error messages
    # @return [Array(Integer, IO, IO)] its process ID, input, and output
    def self.start(command, workspace, log)
      its_input, input = IO.pipe(Encoding::UTF_8)
      output, its_output = IO.pipe(Encoding::UTF_8)
      options = { in: its_input, out: its_output, err: [log, 'w'], chdir: workspace, rlimit_fsize: Clones::MAX_DISK_BYTES }
      # Bundler's settings name files that the compartment can't see.
      pid = Bundler.with_unbundled_env { Process.spawn(*command, options) }
      [pid, input, output]
    ensure
      [its_input, its_output].compact.each(&:close)
    end
  end
end
