# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Where a website's page may be after a common kind of change to the site.
  # These are only guesses, so check them.
  module SitePages
    # Many documentation sites later put a version before every path.
    DOCUMENTATION = %r{\Ahttps?://(?<host>docs?\.[^/?#]+|[^/?#]+\.readthedocs\.(?:io|org))/(?<rest>[^?#]+)\z}i
    VERSIONS = %w[latest stable en/latest en/stable].freeze

    # The path already has a version, so adding another would make no sense.
    HAS_VERSION = %r{(?:\A|/)(?:latest|stable|main|master|v?\d+(?:\.\w+)*)(?:/|\z)}i

    # @param url [String] a broken URL
    # @return [Array<String>] other URLs to try, best first
    def self.variants(url)
      [
        url.sub(/\.html?\z/, '/'), url.sub(/\.html?\z/, ''), url.sub(%r{/index\.html?\z}, '/'),
        url.sub(%r{/\z}, '.html'), url.sub(/\Ahttp:/, 'https:'),
        url.sub(%r{/(main|master|stable)/}, '/latest/'), url.sub(%r{/(main|master|latest)/}, '/stable/'),
        *with_version(url)
      ].uniq - [url]
    end

    def self.with_version(url)
      match = DOCUMENTATION.match(url)
      return [] if match.nil? || HAS_VERSION.match?(match[:rest])

      VERSIONS.map { |version| "https://#{match[:host]}/#{version}/#{match[:rest]}" }
    end
    private_class_method :with_version
  end
end
