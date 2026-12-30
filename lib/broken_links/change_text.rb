# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Show a project's changes to a human. Each old URL is directly above its
  # new one, so it's easy to see what differs; anything else goes after them.
  module ChangeText
    # @param changes [Array<Array>] with the values that ChangeFile::HEADERS
    #   names, all for one project
    # @return [Array<String>]
    def self.lines(changes)
      changes.group_by { |change| change[1] }.flat_map do |field, group|
        [" Field #{field}:", *group.flat_map { |_id, _field, old, new, reason| ["  #{old} →", "  #{new} (#{reason})"] }]
      end
    end
  end
end
