# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Find a project's new home page, if its repository's maintainers told
  # GitHub what it is (as "Website" in the "About" box on its page). We
  # accept nothing weaker, and never ask an AI, because this is how the
  # project identifies itself.
  class HomePage
    # @param project [ProjectData]
    # @param finder [Finder]
    # @param checker [Checker]
    def initialize(project, finder, checker)
      @project = project
      @finder = finder
      @checker = checker
    end

    # We leave alone any justification that cites the old home page, since
    # the new one may not say the same thing. A later run considers those.
    # @return [Array<Array>] a change with the values that
    #   ChangeFile::HEADERS names, or none
    def changes
      new_url = find
      return [] unless new_url

      [[@project['id'], 'homepage_url', @project[:homepage_url], new_url, "its repository's website, according to GitHub"]]
    end

    private

    # @return [String, nil] a replacement for a broken homepage_url
    def find
      old_url = LinkChecker.normalize_url(@project[:homepage_url])
      return unless old_url && @checker[old_url].not_there

      new_url = website
      new_url if new_url && @finder.works?(new_url, old_url) && separate_site?(new_url)
    end

    # @return [String, nil] what GitHub says, without any trailing "/",
    #   since our site removes that from homepage_url
    def website
      name = @finder.project_repo_name
      data = GithubStatus.data(name) if name
      return if data.nil? || data['archived']

      LinkChecker.normalize_url(data['homepage'])&.sub(%r{/+\z}, '')
    end

    # Is it something other than an archive or the repository itself? If it
    # redirects to another domain, its old one may have a new owner.
    def separate_site?(new_url)
      final_url = @checker[new_url].final_url
      Scope.new(nil, nil).include?(final_url, new_url) &&
        [new_url, final_url].none? { |url| in_repository?(url) }
    end

    def in_repository?(url)
      Finder::GITHUB_URL.match(url)&.[](:name)&.casecmp?(@finder.project_repo_name)
    end
  end
end
