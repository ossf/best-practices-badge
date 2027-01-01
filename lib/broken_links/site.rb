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
    # Heroku's connection to a dyno sometimes fails
    HEROKU_TRIES = 3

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

    # @return [Hash] one project's data. The query makes the CDN ask the site,
    #   because the CDN's copy can be old (e.g., after staging is reloaded).
    def project(id)
      get("/projects/#{id}.json?uncached=#{Time.now.to_i}")
    end

    # Send each project's changes together. Then the site saves the project
    # once, so its history gets one new version, not one for each change.
    # Then read the project again, to verify that the changes are there.
    # @param changes [Array<Array>] each [project ID, field, old URL, new URL]
    # @return [Array<String>] what it did about each one: VERIFIED,
    #   NOT VERIFIED, or REJECTED, and the details
    def replace_links(changes)
      changes.group_by(&:first).flat_map { |id, group| edit_project(id, group.map { |change| change.drop(1) }) }
    end

    private

    # @param edits [Array<Array>] see Project.replace_links
    def edit_project(id, edits)
      done = send_edits(id, edits)
      data = project(id)
      done.zip(edits).map do |line, edit|
        # It's REJECTED, yet there, if an earlier try made the change
        shows?(data, *edit) ? line.sub(/\A[A-Z]+/, 'VERIFIED') : line.sub(/\ACHANGED/, 'NOT VERIFIED')
      end
    end

    # @return [Array<String>] the CHANGED or REJECTED line for each edit
    def send_edits(id, edits)
      request = Base64.urlsafe_encode64({ project: id, edits: edits }.to_json)
      output, status = heroku_run('bundle', 'exec', 'rake', 'replace_links', "EDITS=#{request}")
      done = output.lines(chomp: true).grep(/\A(?:CHANGED|REJECTED)/)
      raise Error, "Heroku command failed:\n#{output}" unless status.success? && done.size == edits.size

      done
    end

    # Run a command that's safe to repeat. If we never learn how it ended,
    # the connection failed, so try again. It may have run anyway.
    # @return [Array(String, Process::Status)] its output and status
    def heroku_run(*command)
      (1..HEROKU_TRIES).each do |try|
        output, status = Open3.capture2e(Rails.root.join('script/heroku_run').to_s, HEROKU_APPS[@name], *command)
        output = output.scrub
        return [output, status] if try == HEROKU_TRIES || output.match?(/^Errorcode: \d+\s*$/)

        warn "The connection to Heroku failed; trying again (#{try + 1} of #{HEROKU_TRIES})"
        sleep @pause * 10
      end
    end

    # @return [Boolean] does this field have the new URL, and not the old one?
    def shows?(data, field, old, new)
      text = data[field]
      urls = field == 'homepage_url' ? [text] : LinkChecker.rendered_links(text)
      urls.include?(new) && urls.exclude?(old)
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
