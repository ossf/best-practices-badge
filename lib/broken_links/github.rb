# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'open3'

module BrokenLinks
  # What happened to a file or directory in a GitHub repository, according
  # to Git. We make a temporary clone without the files' contents, which
  # takes seconds. GitHub's API could tell us less, and without a token it
  # allows only 60 requests an hour.
  class Github
    # Usual names of branches, as opposed to versions
    BRANCH = /(?:main|master|develop|development|dev|trunk|HEAD)/

    # A file or directory in a branch. Anything else (e.g., a tag or commit)
    # names a specific version, and we mustn't switch to another.
    FILE = %r{\A/(?<kind>blob|tree)/#{BRANCH}/(?<path>[^?]+?)/?(?:\?.*)?\z}

    # A URL in any kind of text. It can include a little too much (e.g., a
    # period after it), but not things that would change its host.
    LINK = %r{https?://[\w.-]*\w(?:/[^\s<>"'`|(){}\[\]\\]*)?}

    # Follow a file through at most this many renames
    MAX_RENAMES = 5

    # @param rest [String, nil] what's after OWNER/REPO in a URL
    # @return [Array(String, String), nil] its kind ("blob" or "tree") and
    #   path, nil if it isn't a file or directory in a branch
    def self.file(rest)
      match = FILE.match(rest.to_s)
      [match[:kind], unescape(match[:path])] if match
    end

    # @return [String] a URL's path as a file's path, where "+" is just "+"
    def self.unescape(path)
      CGI.unescape(path.gsub('+', '%2B'))
    end

    # @param directory [String] where to put clones; we delete it
    # @param base [String] what goes before OWNER/REPO in a clone's URL
    # @param timeout [Numeric] seconds to allow for each Git command
    def initialize(directory, base: 'https://github.com/', timeout: 120)
      @directory = directory
      @base = base
      @timeout = timeout
      clear
    end

    # Forget every repository, and delete our clones.
    def clear
      FileUtils.rm_rf(@directory)
      @clones = {}
      @paths = {}
      @traces = {}
      @links = {}
    end

    # Clone a repository, if we haven't yet.
    # @param name [String] OWNER/REPO
    # @return [String, nil] the clone's directory, nil if we couldn't
    def clone(name)
      @clones.fetch(name) do
        directory = File.join(@directory, name.tr('/', '_'))
        FileUtils.mkdir_p(@directory)
        done = run('clone', '--quiet', '--bare', '--filter=blob:none', "#{@base}#{name}", directory)
        @clones[name] = (directory if done)
      end
    end

    # @param name [String] OWNER/REPO
    # @return [Hash{String=>String}] path => "blob" or "tree", for the
    #   default branch. It's empty if we couldn't clone the repository.
    def paths(name)
      @paths[name] ||=
        git(name, 'ls-tree', '-r', '-t', '-z', 'HEAD').to_s.split("\0").to_h do |entry|
          info, path = entry.split("\t", 2)
          [path, info.split[1]]
        end
    end

    # @param kind [String] "blob" or "tree"
    # @return [String] the URL of a path in the default branch
    def file_url(name, kind, path)
      escaped = path.split('/').map { |part| ERB::Util.url_encode(part) }.join('/')
      # HEAD is always the default branch, so a version there won't go stale.
      branch = git(name, 'symbolic-ref', '--short', 'HEAD').to_s[/\A#{BRANCH}$/o] || 'HEAD'
      "https://github.com/#{name}/#{kind}/#{branch}/#{escaped}"
    end

    # Where did Git's history say that this file or directory went? We
    # follow a rename only if we're sure; see Commit#renamed.
    # @return [String, nil] its path now, nil if we aren't sure
    def renamed_path(name, path)
      new_path, removed_by = trace(name, path)
      new_path unless removed_by || new_path.nil?
    end

    # @return [Commit, nil] the commit that removed this path (or what we
    #   know it was renamed to)
    def removed_by(name, path)
      trace(name, path).last
    end

    # @return [Boolean] true if we're sure that this path was never in the
    #   default branch
    def never_there?(name, path)
      # If Git fails, we get nil, and aren't sure.
      paths(name).any? && git(name, 'log', '-1', '--format=%H', 'HEAD', '--', path)&.empty?
    end

    # @param commit [Commit]
    # @return [Array<String>] links in its message and in the lines it added
    def added_links(name, commit)
      @links[[name, commit.id]] ||=
        begin
          changes = git(name, 'show', '--format=', '--no-color', '--unified=0', '--diff-filter=AMR', commit.id).to_s
          added = changes.lines.select { |line| line.start_with?('+') && !line.start_with?('+++ ') }
          [commit.message, *added].flat_map { |text| text.scan(LINK) }.uniq
        end
    end

    private

    # Follow a path through its renames.
    # @return [Array(String, Commit)] its last path, and the commit that
    #   removed that (nil if it's still there). Both are nil if we can't
    #   tell, e.g., because it was never there.
    def trace(name, path)
      @traces[[name, path]] ||= follow(name, path)
    end

    def follow(name, path)
      MAX_RENAMES.times do
        return [path, nil] if paths(name).key?(path)

        commit = last_commit(name, path)
        return [nil, nil] unless commit

        new_path = commit.renamed(path)
        return [path, commit] unless new_path

        path = new_path
      end
      [nil, nil]
    end

    def last_commit(name, path)
      id, date, message = git(name, 'log', '-1', '--format=%H%n%as%n%B', 'HEAD', '--', path).to_s.split("\n", 3)
      return unless id

      # To compare files, Git gets the contents of only those it needs.
      changes = git(name, 'show', '--format=', '--name-status', '-z', '-M', id).to_s.split("\0")
      files = []
      files << changes.shift(changes.first.start_with?('R') ? 3 : 2) while changes.any?
      Commit.new(id: id, date: date, message: message.strip, files: files)
    end

    # @return [String, nil] a Git command's output, nil if it failed
    def git(name, *)
      directory = clone(name)
      run("--git-dir=#{directory}", '--literal-pathspecs', *) if directory
    end

    # We don't trust these repositories, so we never check out their files,
    # and we use no credentials and only the protocol we expect.
    def run(*)
      environment = { 'GIT_TERMINAL_PROMPT' => '0', 'GIT_ALLOW_PROTOCOL' => @base[/\A\w+/] }
      output, errors, status = Open3.capture3(
        environment, 'timeout', '--foreground', '--kill-after=10', @timeout.to_s,
        'git', '-c', 'credential.helper=', *
      )
      return output.force_encoding(Encoding::UTF_8).scrub if status.success?

      warn "A git command failed or took too long: #{errors.scrub.squish.truncate(200)}"
    end
  end
end
