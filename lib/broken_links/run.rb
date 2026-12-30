# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'csv'

module BrokenLinks
  # One run of script/fix_broken_links: check projects' links, look for
  # replacements for broken ones, and propose (or make) the changes.
  class Run
    PROPOSAL_HEADERS = %w[project field old new reason].freeze

    # @param site [Site]
    # @param state [State]
    # @param proposals [String] file to write proposed changes to (TSV)
    # @param github [Github]
    # @param ai [Ai, nil]
    # @param apply [Boolean] true to really change the site's data
    # @param out [IO] where to report
    # rubocop:disable-next Metrics/ParameterLists
    def initialize(site:, state:, proposals:, github:, ai: nil, apply: false, checker: Checker.new, out: $stdout)
      @site = site
      @state = state
      @proposals = proposals
      @ai = ai
      @apply = apply
      @checker = checker
      @github = github
      @out = out
      @counts = Hash.new(0)
    end

    # @param ids [Array<Integer>] the projects to do; if none, the next ones
    #   with a badge that we haven't checked recently
    # @param limit [Integer] how many of those to do
    # @return [Hash{Symbol=>Integer}] counts of what happened
    def call(ids: [], limit: 5)
      raise Site::Error, "Known-good sites didn't answer, so our network has a problem" unless @checker.network_ok?

      CSV.open(@proposals, 'w', col_sep: "\t") { |tsv| tsv << PROPOSAL_HEADERS }
      projects(ids, limit).each { |data| fix_project(data) }
      @counts
    end

    # Make the changes in a file of proposals (perhaps after you deleted
    # some lines). It needs only the first 4 columns.
    # @return [Array<String>] what the site did about each one
    def self.apply_file(site, file)
      changes = CSV.read(file, col_sep: "\t", headers: true).map { |row| row.fields.first(4) }
      site.replace_links(changes.map { |id, *rest| [Integer(id, 10), *rest] })
    end

    private

    # @return [Enumerable<Hash>]
    def projects(ids, limit)
      return ids.lazy.map { |id| @site.project(id) } if ids.any?

      @site.badged_projects.lazy.reject { |data| @state.checked?(data['id']) }.first(limit)
    end

    def fix_project(data)
      project = ProjectData.new(data)
      @counts[:projects] += 1
      say "Project #{data['id']} (#{data['name'].to_s.squish.truncate(60)})"
      @retry_later = false
      make(broken_links(project).flat_map { |url| changes_for(project, data, url) })
      @state.checked!(data['id'], retry_later: @retry_later)
      @state.save
    ensure
      @github.clear # Its clones can be large
    end

    # Record proposed changes and, if we were asked to, make them.
    def make(changes)
      return if changes.empty?

      CSV.open(@proposals, 'a', col_sep: "\t") { |tsv| changes.each { |change| tsv << change } }
      return unless @apply

      @site.replace_links(changes.map { |change| change.first(4) }).each { |line| say "  #{line}" }
    end

    # @return [Array<String>] URLs that evidence uses and that are broken,
    #   not just having an outage
    def broken_links(project)
      base_urls = project.base_link_urls
      @checker.failures(project.link_urls_in_use).select do |url|
        @counts[:broken] += 1
        note =
          if base_urls.key?(url) then "is its #{base_urls[url]}, so its owner must fix it"
          elsif !@checker[url].not_there && !@state.no_answer_again?(url)
            @retry_later = true
            "didn't answer; we'll try again another day"
          end
        say "  #{url} #{note}" if note
        note.nil?
      end
    end

    def changes_for(project, data, url)
      locations = project.link_locations[url]
      finder = finder(project, data, locations)
      found = finder.find(url)
      @counts[found ? :replaced : :not_found] += 1
      return say_not_found(url, finder.refused) unless found

      locations.map do |field, old|
        new = found.same_page ? "#{found.url}#{old[/#.*/]}" : found.url
        say "  In project #{data['id']} #{field} change #{old} to #{new} (#{found.reason})"
        [data['id'], field, old, new, found.reason]
      end
    end

    def say_not_found(url, refused)
      say "  #{[url, 'no replacement found', refused].compact.join(': ')}"
    end

    def finder(project, data, locations)
      if @ai
        ask_ai =
          lambda do |url, &help|
            @state.suggestion("#{data['id']} #{url}") do
              say "  Asking the AI about #{url}"
              more, clone = help.call
              @ai.suggest(facts(data, url, locations.keys.first).merge(more), clone: clone)
            end
          end
      end
      Finder.new(project, checker: @checker, github: @github, ask_ai: ask_ai)
    end

    def facts(data, url, field)
      name = field.to_s.delete_suffix('_justification').to_sym
      criterion = Criteria[Criteria.get_levels(name).first][name]
      {
        'Broken URL' => url, 'Project' => data['name'], 'Repository' => data['repo_url'],
        'Website' => data['homepage_url'],
        'Question' => ActionController::Base.helpers.strip_tags(criterion.description),
        'Answer' => data["#{name}_status"], 'Reason for the answer' => data[field.to_s]
      }
    end

    # @return [Array] nothing, so callers can return what we return
    def say(text)
      @out.puts text
      []
    end
  end
end
