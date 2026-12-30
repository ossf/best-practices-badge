# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'net/http'
require 'open3'

module BrokenLinks
  # A deployment of this app: read its projects through its public JSON,
  # and change them by running our rake task on Heroku.
  class Site
    class Error < StandardError; end

    HOSTS = { 'staging' => 'staging.bestpractices.dev', 'production' => 'www.bestpractices.dev' }.freeze
    HEROKU_APPS = { 'staging' => 'staging-bestpractices', 'production' => 'production-bestpractices' }.freeze
    # [lowest, highest] tiered_percentage: gold, silver, then passing
    LEVELS = [[300, 300], [200, 299], [100, 199]].freeze
    # The site allows 31 requests in 15 seconds, and others use it too
    SECONDS_PER_REQUEST = 1.0

    attr_reader :name

    # @param name [String] a key of HOSTS
    def initialize(name, pause: SECONDS_PER_REQUEST)
      @name = name
      @host = HOSTS[name] || raise(ArgumentError, "No site named #{name}")
      @pause = pause
    end

    # Every project with a metal badge, like the daily link check's order:
    # highest level first, then least recently edited.
    # @return [Enumerator<Hash>] it loads pages only as needed
    def badged_projects
      Enumerator.new do |projects|
        LEVELS.each do |lowest, highest|
          (1..).each do |page|
            found = projects_page(gteq: lowest, lteq: highest, sort: 'updated_at', sort_direction: 'asc', page: page)
            break if found.empty?

            found.each { |project| projects << project }
          end
        end
      end
    end

    # @return [Hash] one project's data
    def project(id)
      get("/projects/#{id}.json")
    end

    # Send each project's changes together. Then the site saves the project
    # once, so its history gets one new version, not one for each change.
    # @param changes [Array<Array>] each [project ID, field, old URL, new URL]
    # @return [Array<String>] what it did about each one
    def replace_links(changes)
      changes.group_by(&:first).flat_map { |id, group| edit_project(id, group.map { |change| change.drop(1) }) }
    end

    private

    # @param edits [Array<Array>] see Project.replace_links
    def edit_project(id, edits)
      request = Base64.urlsafe_encode64({ project: id, edits: edits }.to_json)
      output, status = Open3.capture2e(
        Rails.root.join('script/heroku_run').to_s, HEROKU_APPS[@name],
        'bundle', 'exec', 'rake', 'replace_links', "EDITS=#{request}"
      )
      output = output.scrub
      done = output.lines(chomp: true).grep(/\A(?:CHANGED|REJECTED)/)
      raise Error, "Heroku command failed:\n#{output}" unless status.success? && done.size == edits.size

      done
    end

    # @return [Array<Hash>] empty if it's after the last page
    def projects_page(query)
      get("/en/projects.json?#{query.to_query}")
    end

    def get(path)
      sleep @pause
      response = Net::HTTP.get_response(URI("https://#{@host}#{path}"))
      raise Error, "#{@host}#{path} answered #{response.code}" unless response.is_a?(Net::HTTPSuccess)

      JSON.parse(response.body)
    end
  end
end
