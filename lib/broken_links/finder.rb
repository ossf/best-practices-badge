# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Find a working URL to replace one of a project's broken links. No human
  # checks the answer, so we answer only if we have good reason to be sure.
  class Finder
    # @!attribute url [String] the new URL
    # @!attribute reason [String] how we found it
    # @!attribute same_page [Boolean] true if it's the same page in a new
    #   place, so the old link's #fragment should still work
    Replacement = Data.define(:url, :reason, :same_page)

    GITHUB_URL =
      %r{\Ahttps?://(?:www\.)?github\.com/(?<name>[\w.-]+/[\w.-]+?)(?:\.git)?(?<rest>[/?].*)?\z}i

    # A file or directory in a branch. Anything else (e.g., a tag or commit)
    # names a specific version, and we mustn't switch to another.
    GITHUB_FILE = %r{\A/(?<kind>blob|tree)/#{Github::BRANCH}/(?<path>[^?]+?)/?(?:\?.*)?\z}

    # Names that say little, so another file with that name may be unrelated
    GENERIC_NAME = /\A(?:readme|index|main|setup|config|package|license|licence|copying|makefile|__init__)\b/i

    # Documents about a whole project. The same name elsewhere (e.g., in
    # packages/foo/) is about only part of it.
    PROJECT_DOCUMENT =
      /\A(?:contributing|security|change-?log|changes|news|code[_-]of[_-]conduct|governance|maintainers|dco|support|roadmap)\b/i
    PROJECT_DOCUMENT_DIRECTORY = /\A(?:\.|\.github|docs?)\z/i

    # Other projects' files, or files that aren't about the project
    UNRELATED_DIRECTORY =
      %r{(?:\A|/)(?:vendor|third[_-]?party|node_modules|external|deps|examples?|templates?|tests?|testdata|fixtures)/}i

    MISSING_PAGE = 'no-such-page-fd3b1c'

    # @param project [ProjectData]
    # @param checker [Checker]
    # @param github [Github]
    # @param ask_ai [#call, nil] given a URL, returns an AI's suggestion
    def initialize(project, checker:, github:, ask_ai: nil)
      @project = project
      @checker = checker
      @github = github
      @ask_ai = ask_ai
      @scope = Scope.new([project[:repo_url], project[:homepage_url]])
    end

    # @param url [String] the broken URL, normalized (so it has no fragment)
    # @return [Replacement, nil]
    def find(url)
      match = GITHUB_URL.match(url)
      found = match ? github_replacement(url, match) : site_replacement(url)
      found || ai_replacement(url)
    end

    private

    # Does the new URL work, and can we believe that it does?
    def works?(new_url, old_url)
      return false if new_url == old_url || !ProjectLinkChecking::REPLACEMENT_URL.match?(new_url)

      answer = @checker[new_url]
      # Many sites redirect a missing page to their front page
      answer.status == :ok && (path(answer.final_url).present? || path(new_url).empty?) &&
        reports_missing_pages?(new_url)
    end

    # If a site says that every page exists, "it works" means nothing.
    def reports_missing_pages?(url)
      return true if GITHUB_URL.match?(url)

      parent = url[%r{\Ahttps?://[^/?#]+(?:/[^?#]*/(?=[^/?#]))?}].chomp('/')
      @checker["#{parent}/#{MISSING_PAGE}"].status == :fail
    end

    def path(url)
      Addressable::URI.parse(url).path.delete('/')
    end

    def replacement(new_url, old_url, reason)
      Replacement.new(url: new_url, reason: reason, same_page: true) if new_url && works?(new_url, old_url)
    end

    def github_replacement(url, match)
      repo = @github.repo(match[:name])
      return project_repo_replacement(url, match) unless repo

      file = GITHUB_FILE.match(match[:rest].to_s)
      return unless file

      path, reason = github_path(repo, file[:kind], CGI.unescape(file[:path].gsub('+', '%2B')))
      replacement(@github.file_url(repo, file[:kind], path), url, reason) if path
    end

    # The repository moved to another owner without a redirect
    def project_repo_replacement(url, match)
      ours = GITHUB_URL.match(@project[:repo_url].to_s)
      return unless ours && ours[:name].split('/').last.casecmp?(match[:name].split('/').last)

      replacement("https://github.com/#{ours[:name]}#{match[:rest]}", url, "the project's current repository")
    end

    # @return [Array(String, String), nil] the path now, and how we know
    def github_path(repo, kind, path)
      type = @github.paths(repo)
      same_kind = type.keys.select { |other| type[other] == kind }
      same_path = same_kind.select { |other| other.casecmp?(path) }
      return [same_path.first, 'same path, but another branch or letter case'] if same_path.one?

      renamed = @github.renamed_path(repo, path) if kind == 'blob' && type.any?
      return [renamed, "a rename in Git's history"] if renamed

      named = same_name(same_kind, path)
      [named, 'the only file with that name'] if named
    end

    def same_name(paths, path)
      name = File.basename(path)
      return if GENERIC_NAME.match?(name)

      found = paths.select { |other| File.basename(other).casecmp?(name) }
      return unless found.one?
      return if UNRELATED_DIRECTORY.match?(found.first) && !UNRELATED_DIRECTORY.match?(path)
      return if PROJECT_DOCUMENT.match?(name) && !PROJECT_DOCUMENT_DIRECTORY.match?(File.dirname(found.first))

      found.first
    end

    # The same page, after a common kind of change to a site
    def site_replacement(url)
      variants = [
        url.sub(/\.html?\z/, '/'), url.sub(/\.html?\z/, ''), url.sub(%r{/index\.html?\z}, '/'),
        url.sub(%r{/\z}, '.html'), url.sub(/\Ahttp:/, 'https:'),
        url.sub(%r{/(main|master|stable)/}, '/latest/'), url.sub(%r{/(main|master|latest)/}, '/stable/')
      ]
      variants.uniq.each do |new_url|
        found = replacement(new_url, url, 'the same page, after a common kind of URL change')
        return found if found && @scope.include?(@checker[new_url].final_url, url)
      end
      nil
    end

    def ai_replacement(url)
      new_url = @ask_ai&.call(url)
      return unless new_url && @scope.include?(new_url, url) && specific?(new_url) && works?(new_url, url)
      return if @scope.exclude?(@checker[new_url].final_url, url)

      Replacement.new(url: new_url, reason: 'found by AI', same_page: false)
    end

    # A home page isn't evidence of anything in particular.
    def specific?(url)
      match = GITHUB_URL.match(url)
      match ? match[:rest].to_s.length > 1 : path(url).present?
    end
  end
end
