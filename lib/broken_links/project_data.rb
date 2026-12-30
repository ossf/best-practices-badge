# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # A project as a site's JSON describes it. It uses the app's own code to
  # find links, but needs no database.
  class ProjectData
    include ProjectLinkChecking

    # @param data [Hash{String=>Object}] one project from the site's JSON
    def initialize(data)
      @data = data
    end

    def [](field)
      value = @data[field.to_s]
      return value unless field.to_s.end_with?('_status')

      CriterionStatus::STATUS_VALUES.index(value) || CriterionStatus::UNKNOWN
    end

    # @return [String, nil] a criterion's answer as the site shows it, e.g., "Met"
    def status_name(criterion)
      @data["#{criterion}_status"]
    end
  end
end
