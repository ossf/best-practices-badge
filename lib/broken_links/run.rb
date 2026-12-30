# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # One run of script/fix_broken_links: check projects' links, look for
  # replacements for broken ones, and propose (or make) the changes.
  class Run
    # @param site [Site]
    # @param state [State]
    # @param proposals [ChangeFile] where to put changes we propose
    # @param refused [ChangeFile] where to put the AI's suggestions that we
    #   refused
    # @param github [Github]
    # @param ai [Ai, nil]
    # @param apply [Boolean] true to really change the site's data
    # @param out [IO] where to report
    # rubocop:disable-next Metrics/ParameterLists
    def initialize(site:, state:, proposals:, refused:, github:, ai: nil, apply: false, checker: Checker.new, out: $stdout)
      @site = site
      @state = state
      @proposals = proposals
      @refused = refused
      @questions = Questions.new(ai, state, github) if ai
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

      projects(ids, limit).each { |data| fix_project(data) }
      @counts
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
      make(changes(project, Finder.new(project, checker: @checker, github: @github)))
      @state.checked!(data['id'])
      @state.save
    ensure
      @github.clear # Its clones can be large
    end

    # Show and record proposed changes and, if we were asked to, make them.
    def make(changes)
      changes.each { |id, field, old, new, reason| say "  In project #{id} #{field} change #{old} to #{new} (#{reason})" }
      return if changes.empty?

      @proposals.add(changes)
      @site.replace_links(changes.map { |change| change.first(4) }).each { |line| say "  #{line}" } if @apply
    end

    # We replace a link only if a server said that the page isn't there (see
    # LinkChecker::NOT_THERE_CODES). Anything else, e.g., no answer, could be
    # an outage, however long it lasts.
    # @param base_note [String] what to say about a home page or repository
    # @return [Array<String>] URLs that evidence uses and that we may replace
    def broken_links(project, base_note)
      base_urls = project.base_link_urls
      @checker.failures(project.link_urls_in_use).select do |url|
        @counts[:broken] += 1
        note =
          if base_urls.key?(url) then "is its #{base_urls[url]}, #{base_note}"
          elsif !@checker[url].not_there then "failed, but no server said that it isn't there, so we leave it alone"
          end
        say "  #{url} #{note}" if note
        note.nil?
      end
    end

    # @return [Array<Array>] with the values that ChangeFile::HEADERS names
    def changes(project, finder)
      home_page = HomePage.new(project, finder, @checker).changes
      @counts[:replaced] += 1 if home_page.any?
      note = home_page.any? ? 'and GitHub has a new one' : 'so its owner must fix it'
      urls = broken_links(project, note)
      found = urls.index_with { |url| finder.find(url) }.compact
      home_page + found.flat_map { |url, replacement| replace(project, url, replacement) } +
        ask(project, finder, urls - found.keys, found.transform_values(&:url))
    end

    def replace(project, url, replacement)
      @counts[:replaced] += 1
      project.link_locations[url].map do |field, old|
        new = replacement.same_page ? "#{replacement.url}#{old[/#.*/]}" : replacement.url
        [project['id'], field, old, new, replacement.reason]
      end
    end

    # @param found [Hash{String=>String}] what the rules found, old => new
    def ask(project, finder, urls, found)
      return [] if urls.empty?
      return urls.flat_map { |url| not_found(url, :not_found, 'no rule found a replacement') } unless @questions

      say "  Asking the AI about #{urls.size} link(s)"
      answers = note_repeats(@questions.answers(project, finder, urls, found))
      urls.flat_map { |url| change_from(project, finder, url, answers[url]) }
    end

    # @param answer [Worksheet::Answer]
    def change_from(project, finder, url, answer)
      return not_found(url, :unanswered, answer.problem) if answer.problem
      return not_found(url, :none, "the AI found no replacement: #{answer.why}") unless answer.url

      problem = finder.problem(answer.url, url)
      return refuse(project, url, answer, problem) if problem

      replace(project, url, Finder::Replacement.new(url: answer.url, reason: "found by AI: #{answer.why}", same_page: false))
    end

    def refuse(project, url, answer, problem)
      reason = "#{problem} (the AI said: #{answer.why})"
      @refused.add(project.link_locations[url].map { |field, old| [project['id'], field, old, answer.url, reason] })
      not_found(url, :refused, "the AI suggested #{answer.url}, but #{problem}")
    end

    # @param count [Symbol] what to count it as
    def not_found(url, count, why)
      @counts[count] += 1
      say "  #{url}: #{why}"
    end

    # One new page for several old ones can be right (e.g., pyproject.toml
    # replaced several files), but it can also mean that the AI is guessing.
    # @return [Hash] the same answers
    def note_repeats(answers)
      answers.values.filter_map(&:url).tally.each do |url, count|
        say "  Please check: the AI gave #{url} for #{count} different links" if count > 1
      end
      answers
    end

    # @return [Array] nothing, so callers can return what we return
    def say(text)
      @out.puts text
      []
    end
  end
end
