# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'public_suffix'

module BrokenLinks
  # Is a URL that an AI suggested somewhere this project's evidence could
  # plausibly be? A page that loads isn't necessarily the project's, and web
  # pages could try to mislead the AI. We accept only the old link's site
  # and the project's own repository and website, including other hosts in
  # those sites' registered domains (e.g., example.org). Many projects say that
  # their website is their repository, so we also accept a site that the
  # project's entry links to and that's named for its repository or owner.
  # Finally, we accept a site that the commit that removed the old file
  # points to.
  class Scope
    # On these, a site is a host plus its first part(s) of the path (e.g.,
    # github.com/OWNER), because unrelated projects share the host.
    SHARED_HOSTS = {
      'github.com' => 1, 'gitlab.com' => 1, 'bitbucket.org' => 1, 'codeberg.org' => 1, 'gitee.com' => 1,
      'git.sr.ht' => 1, 'sr.ht' => 1, 'medium.com' => 1, 'launchpad.net' => 1, 'salsa.debian.org' => 1,
      'raw.githubusercontent.com' => 1, 'gitlab.freedesktop.org' => 1, 'gitlab.gnome.org' => 1,
      'sourceforge.net' => 2, 'pypi.org' => 2, 'npmjs.com' => 2, 'crates.io' => 2, 'rubygems.org' => 2,
      'packagist.org' => 2, 'hub.docker.com' => 2, 'groups.google.com' => 2, 'sites.google.com' => 2,
      'docs.google.com' => 3, 'drive.google.com' => 3, 'youtube.com' => 2
    }.freeze

    # In these domains, each host can belong to someone else. PublicSuffix
    # already knows about many others, e.g., github.io.
    SHARED_DOMAINS =
      (SHARED_HOSTS.keys.map { |host| PublicSuffix.domain(host) } + %w[
        apache.org atlassian.net eclipse.org fandom.com gitbooks.io slack.com sourceforge.io substack.com
        wordpress.com zendesk.com zulipchat.com
      ]).uniq.freeze

    # Archives show what was true once, but we need evidence that works now.
    ARCHIVE_HOST = /(?:\A|\.)archive\.(?:org|today|is|ph|li|md|vn|fo)\z/

    # Repositories have these names, but so do many projects' hosts.
    GENERIC_NAMES = %w[api app blog docs web website wiki www].freeze

    # @param repo_url [String, nil] the project's repository
    # @param homepage_url [String, nil]
    # @param cited [Enumerable<String>] every URL in the project's entry
    def initialize(repo_url, homepage_url, cited: [])
      @main_urls = [repo_url, homepage_url].compact_blank
      # A name is weaker evidence, so accept only that host, not its domain.
      @project_urls = @main_urls + cited.select { |url| named_for?(url, repo_url) }
    end

    # @param url [String] the URL to consider
    # @param old_url [String] the broken URL it would replace
    # @param pointers [Array<String>] links to where the old page probably
    #   went (see Clues#links); we accept only exactly those sites
    def include?(url, old_url, pointers = [])
      host = self.class.host(url)
      return false if host.blank? || ARCHIVE_HOST.match?(host)

      same_site?(url, old_url) || pointers.any? { |other| site(url, 2) == site(other, 2) } ||
        [old_url, *@main_urls].any? { |other| same_domain?(url, other) } ||
        @project_urls.any? { |ours| same_site?(url, ours) || subdomain?(host, ours) }
    end

    def exclude?(url, old_url, pointers = [])
      !include?(url, old_url, pointers)
    end

    # @return [String, nil] the URL's host, without any "www.", if it's valid
    def self.host(url)
      Addressable::URI.parse(url)&.host.to_s.downcase.delete_prefix('www.')
    rescue Addressable::URI::InvalidURIError
      nil
    end

    private

    def same_site?(url, other)
      site(url) == site(other)
    end

    def same_domain?(url, other)
      domain = domain(url)
      domain.present? && domain == domain(other)
    end

    # @return [String, nil] the URL's registered domain, nil if it has none or
    #   its hosts may have different owners
    def domain(url)
      host = self.class.host(url).to_s
      return if host.match?(/\A[\d.]*\z/) # An IP address

      domain = PublicSuffix.domain(host)
      domain if SHARED_DOMAINS.exclude?(domain)
    end

    # Is part of the URL's host (other than its last part, e.g., "org") the
    # name of the repository or its owner?
    def named_for?(url, repo_url)
      names = repo_url.to_s.downcase.delete_suffix('.git').split('/').drop(3).first(2) - GENERIC_NAMES
      host = self.class.host(url).to_s
      names.intersect?([host, *host.split('.')[...-1]])
    end

    def subdomain?(host, url)
      parent = self.class.host(url)
      parent.present? && !SHARED_HOSTS.key?(parent) && host.end_with?(".#{parent}")
    end

    # @param least [Integer] on a shared host, use at least this many parts
    #   of the path (e.g., 2 for github.com/OWNER/REPO)
    def site(url, least = 0)
      host = self.class.host(url)
      parts = SHARED_HOSTS.key?(host) ? [SHARED_HOSTS[host], least].max : 0
      [host, *Addressable::URI.parse(url).path.downcase.split('/').compact_blank.first(parts)]
    rescue Addressable::URI::InvalidURIError
      [url]
    end
  end
end
