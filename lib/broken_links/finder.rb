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

    # @return [String, nil] what the AI suggested and why we refused it
    attr_reader :refused

    # @param project [ProjectData]
    # @param checker [Checker]
    # @param github [Github]
    # @param ask_ai [#call, nil] given a URL, returns an AI's suggestion. Its
    #   block returns facts about the URL (a Hash) and the directory of a Git
    #   clone (or nil); that can be slow, so call it only if you need it.
    def initialize(project, checker:, github:, ask_ai: nil)
      @project = project
      @checker = checker
      @github = github
      @moved_path = MovedPath.new(github)
      @ask_ai = ask_ai
      @scope = Scope.new(project[:repo_url], project[:homepage_url], cited: project.link_locations.keys)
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
      name = current_name(match[:name])
      return project_repo_replacement(url, match) unless name

      kind, old_path = Github.file(match[:rest])
      return unless kind

      path, reason = @moved_path.find(name, kind, old_path)
      replacement(@github.file_url(name, kind, path), url, reason) if path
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

    # Help an AI with what Git says. We give it a clone of the broken
    # link's repository or, if that isn't one, of the project's, since that
    # may have the source of the project's website.
    # @return [Array(Hash{String=>String}, String)] facts, and the clone's directory
    def ai_help(url)
      match = GITHUB_URL.match(url)
      name = current_name(match[:name]) if match
      _kind, path = Github.file(match[:rest]) if name
      name ||= project_repo_name
      clone = @github.clone(name) if name
      facts = clone ? { 'Cloned repository' => "https://github.com/#{name}" } : {}
      commit = @github.removed_by(name, path) if path
      [facts.merge(commit ? commit.facts : {}), clone]
    end

    def project_repo_name
      match = GITHUB_URL.match(@project[:repo_url].to_s)
      current_name(match[:name]) if match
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
      new_url = @ask_ai&.call(url) { ai_help(url) }
      return unless new_url

      problem = ai_problem(new_url, url)
      return Replacement.new(url: new_url, reason: 'found by AI', same_page: false) unless problem

      @refused = "the AI suggested #{new_url}, but #{problem}"
      nil
    end

    # @return [String, nil] why we refuse the AI's suggestion, nil if we don't
    def ai_problem(new_url, url)
      return "that isn't on a site we accept" if @scope.exclude?(new_url, url)
      return "that isn't a specific page" unless specific?(new_url)
      return "we can't confirm that it works" unless works?(new_url, url)

      "that redirects to a site we don't accept" if @scope.exclude?(@checker[new_url].final_url, url)
    end

    # A home page isn't evidence of anything in particular.
    def specific?(url)
      match = GITHUB_URL.match(url)
      match ? match[:rest].to_s.length > 1 : path(url).present?
    end
  end
end
