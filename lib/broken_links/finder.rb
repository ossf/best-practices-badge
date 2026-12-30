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

    MISSING_PAGE = 'no-such-page-fd3b1c'

    # @param project [ProjectData]
    # @param checker [Checker]
    # @param github [Github]
    def initialize(project, checker:, github:)
      @project = project
      @checker = checker
      @github = github
      @moved_path = MovedPath.new(github)
      @scope = Scope.new(project[:repo_url], project[:homepage_url], cited: project.link_locations.keys)
      @clues = {}
    end

    # Use our rules.
    # @param url [String] the broken URL, normalized (so it has no fragment)
    # @return [Replacement, nil]
    def find(url)
      match = GITHUB_URL.match(url)
      match ? github_replacement(url, match) : site_replacement(url)
    end

    # Should we refuse the AI's suggestion? We don't trust it.
    # @param new_url [String]
    # @param url [String] the broken URL
    # @return [String, nil] why we refuse it, nil if we don't
    def problem(new_url, url)
      return "it isn't on a site we accept" if outside?(new_url, url)
      return "it isn't a specific page" unless specific?(new_url)
      return "we can't confirm that it works" unless works?(new_url, url)

      return "it redirects to a site we don't accept" if outside?(@checker[new_url].final_url, url)

      RawData.problem(@checker[new_url].content_type, url)
    end

    # @param url [String] a broken URL
    # @return [Clues]
    def clues(url)
      @clues[url] ||=
        begin
          match = GITHUB_URL.match(url)
          name = current_name(match[:name]) if match
          _kind, path = Github.file(match[:rest]) if name
          Clues.new(@github, name, path)
        end
    end

    # @return [String, nil] OWNER/REPO, nil if it isn't on GitHub now
    def project_repo_name
      GITHUB_URL.match(@project[:repo_url].to_s)&.then { |match| current_name(match[:name]) }
    end

    # If so, there's little to find the project's pages with, and its owner
    # must fix the entry anyway, so it isn't worth the AI's time.
    # @return [Boolean] true if a server says that the project's repository
    #   isn't there, wherever it was
    def project_repo_gone?
      url = LinkChecker.normalize_url(@project[:repo_url])
      url.present? && @checker[url].not_there
    end

    # Does the new URL work, and can we believe that it does?
    def works?(new_url, old_url)
      return false if new_url == old_url || !ProjectLinkChecking::REPLACEMENT_URL.match?(new_url)

      answer = @checker[new_url]
      # Many sites redirect a missing page to their front page
      answer.status == :ok && (path(answer.final_url).present? || path(new_url).empty?) &&
        reports_missing_pages?(new_url)
    end

    private

    def outside?(new_url, url)
      # Getting the pointers can be slow, so do it only if they matter.
      @scope.exclude?(new_url, url) && @scope.exclude?(new_url, url, clues(url).links)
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
      name = current_name(match[:name])
      return project_repo_replacement(url, match) unless name

      kind, old_path = Github.file(match[:rest])
      return incomplete_replacement(name, url, match[:rest]) unless kind

      path, reason = @moved_path.find(name, kind, old_path)
      return replacement(@github.file_url(name, kind, path), url, reason) if path

      owner_replacement(name, url, old_path) if kind == 'blob'
    end

    # Someone wrote OWNER/REPO/FILE, without the "/blob/BRANCH" that GitHub needs
    def incomplete_replacement(name, url, rest)
      path = @moved_path.same_path(name, 'blob', Github.unescape(rest.to_s.delete_prefix('/')))
      replacement(@github.file_url(name, 'blob', path), url, 'that file, with its full URL') if path
    end

    # GitHub shows some files from the owner's repository named ".github" for
    # every repository that doesn't have its own.
    def owner_replacement(name, url, old_path)
      return unless @moved_path.owner_wide?(name, old_path)

      shared = current_name("#{name.split('/').first}/.github")
      path = @moved_path.owner_file(shared, old_path) if shared && shared != name
      replacement(@github.file_url(shared, 'blob', path), url, "the owner's file for all its repositories") if path
    end

    # The repository moved to another owner without a redirect
    def project_repo_replacement(url, match)
      ours = GITHUB_URL.match(@project[:repo_url].to_s)
      return unless ours && ours[:name].split('/').last.casecmp?(match[:name].split('/').last)

      replacement("https://github.com/#{ours[:name]}#{match[:rest]}", url, "the project's current repository")
    end

    # @return [String, nil] a repository's OWNER/REPO now, nil if it's gone
    def current_name(name)
      answer = @checker["https://github.com/#{name}"]
      GITHUB_URL.match(answer.final_url)&.[](:name) if answer.status == :ok
    end

    # The same page, after a common kind of change to a site
    def site_replacement(url)
      SitePages.variants(url).each do |new_url|
        found = replacement(new_url, url, 'the same page, after a common kind of URL change')
        return found if found && @scope.include?(@checker[new_url].final_url, url)
      end
      nil
    end

    # A home page isn't evidence of anything in particular.
    def specific?(url)
      match = GITHUB_URL.match(url)
      match ? match[:rest].to_s.length > 1 : path(url).present?
    end
  end
end
