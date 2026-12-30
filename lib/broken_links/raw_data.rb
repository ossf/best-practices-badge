# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Data can be good evidence (e.g., an API's definition), but it's a poor
  # replacement for a page that people read. So notice only that change.
  module RawData
    # Data for programs. XHTML is a page, though its type ends in "xml".
    DATA_TYPE = %r{\A(?:application|text)/(?!xhtml)(?:[\w.-]+[+-])?(?:json|xml|yaml)\z}i

    # URLs that probably gave data, not a page
    DATA_URL = %r{\Ahttps?://(?:api|raw)\.|\.(?:json|xml|ya?ml|rss|atom)(?:[?/]|\z)|[?&]format=(?:json|xml|yaml)\b}i

    # GitHub shows a data file in a page, so this never refuses its "blob"
    # URLs.
    # @param content_type [String, nil] the new URL's, nil if we don't know
    # @param old_url [String]
    # @return [String, nil] why we refuse the new URL, nil if we don't
    def self.problem(content_type, old_url)
      return if !DATA_TYPE.match?(content_type) || DATA_URL.match?(old_url)

      "it's data for programs, and the old link was probably a page for people"
    end
  end
end
