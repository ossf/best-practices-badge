# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Which projects to do next, if nobody named any.
  module NextProjects
    # Choose projects that we've never checked first. Only when there are no
    # more of those, redo those that we didn't check recently, oldest check
    # first.
    # @param site [Site]
    # @param state [State]
    # @param limit [Integer] choose at most this many
    # @return [Array<Hash>]
    def self.choose(site, state, limit)
      earlier = {} # We may see thousands of these, so keep only IDs and dates
      never_checked =
        site.badged_projects.lazy.reject do |data|
          date = state.checked_on(data['id'])
          earlier[data['id']] = date if date && !state.checked?(data['id'])
          date
        end.first(limit)
      again = earlier.min_by(limit - never_checked.size, &:last)
      never_checked + again.map { |id, _date| site.project(id) }
    end
  end
end
