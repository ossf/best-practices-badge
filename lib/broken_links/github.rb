# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'open3'
require 'open-uri'

module BrokenLinks
  # What we need from GitHub's API. If GH_TOKEN is set we use the "gh"
  # command, which handles authentication. Otherwise we use plain HTTPS,
  # which needs no setup, but GitHub allows only 60 such requests an hour.
  class Github
    class Error < StandardError; end

    # No such thing, an empty repository, a commit it doesn't have, or
    # unavailable for legal reasons
    MISSING = /\b(?:404|409|422|451)\b/

    # Usual names of branches, as opposed to versions
    BRANCH = /(?:main|master|develop|development|dev|trunk|HEAD)/

    # If a file was renamed to have one of these words, its purpose changed.
    NEW_PURPOSE = /(?:\A|[_.-])(?:tests?|examples?|templates?|old|deprecated|legacy|archived?)(?:[_.-]|\z)/i

    # Follow a file through at most this many renames
    MAX_RENAMES = 5

    def initialize
      @answers = {}
    end

    # @param name [String] OWNER/REPO, which may be an old name
    # @return [Hash, nil] the repository's data, nil if it's gone
    def repo(name)
      api("repos/#{name}")
    end

    # @param repo [Hash] from #repo
    # @return [Hash{String=>String}] path => "blob" or "tree", for the
    #   default branch. It's empty if GitHub didn't give us the whole list,
    #   since then we can't tell if a file's name is unique.
    def paths(repo)
      tree = api("repos/#{repo['full_name']}/git/trees/#{repo['default_branch']}?recursive=1")
      return {} if tree.nil? || tree['truncated']

      tree['tree'].to_h { |entry| entry.values_at('path', 'type') }
    end

    # @param kind [String] "blob" or "tree"
    # @return [String] the URL of a path in the default branch
    def file_url(repo, kind, path)
      escaped = path.split('/').map { |part| ERB::Util.url_encode(part) }.join('/')
      # HEAD is always the default branch, so a version there won't go stale.
      branch = repo['default_branch'][/\A#{BRANCH}\z/o] || 'HEAD'
      "https://github.com/#{repo['full_name']}/#{kind}/#{branch}/#{escaped}"
    end

    # Where did Git's history say that this file went? We follow a rename
    # only if the file's content or its name (ignoring its extension and
    # case) stayed the same. Otherwise it may be a different document, e.g.,
    # setup.py is often "renamed" to pyproject.toml.
    # @return [String, nil] its path now, nil if we aren't sure
    def renamed_path(repo, path)
      paths = paths(repo)
      MAX_RENAMES.times do
        path = next_path(repo['full_name'], path)
        return path if path.nil? || paths.key?(path)
      end
      nil
    end

    private

    def next_path(name, path)
      commit = api("repos/#{name}/commits?per_page=1&path=#{ERB::Util.url_encode(path)}")&.first
      return unless commit

      files = api("repos/#{name}/commits/#{commit['sha']}")&.fetch('files', nil) || []
      file = files.find { |f| f['previous_filename'] == path }
      file['filename'] if file && same_document?(path, file['filename'], file['changes'])
    end

    def same_document?(old_path, new_path, changes)
      (changes.zero? || stem(old_path) == stem(new_path)) && !new_purpose?(old_path, new_path)
    end

    def new_purpose?(old_path, new_path)
      NEW_PURPOSE.match?(File.basename(new_path)) && !NEW_PURPOSE.match?(File.basename(old_path))
    end

    def stem(path)
      File.basename(path, '.*').downcase
    end

    # @return [Hash, Array, nil] the JSON, nil if there's no such thing
    def api(path)
      @answers.fetch(path) do
        json = ENV['GH_TOKEN'].present? ? gh_api(path) : https_api(path)
        @answers[path] = json && JSON.parse(json)
      end
    end

    # @return [String, nil]
    def gh_api(path)
      output, errors, status = Open3.capture3('gh', 'api', path)
      return output if status.success?

      raise Error, "gh api #{path}: #{errors}" unless errors[/HTTP \d+/]&.match?(MISSING)
    end

    # This follows redirects, which GitHub uses for renamed repositories.
    # @return [String, nil]
    def https_api(path)
      URI("https://api.github.com/#{path}").open(&:read)
    rescue OpenURI::HTTPError => e
      code = e.io.status.first
      return if MISSING.match?(code)

      hint = ' (perhaps its hourly limit; set GH_TOKEN to raise that)' if %w[403 429].include?(code)
      raise Error, "GitHub answered #{code} for #{path}#{hint}"
    end
  end
end
