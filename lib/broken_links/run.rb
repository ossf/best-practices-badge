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
    # @param refused [ChangeFile] where to put replacements that we refused
    # @param github [Github]
    # @param ai [Ai, nil]
    # @param apply [Boolean] true to really change the site's data
    # @param saved_copy [#shared_text] see SavedCopy
    # @param out [IO] where to report
    # rubocop:disable-next Metrics/ParameterLists
    def initialize(
      site:,
      state:,
      proposals:,
      refused:,
      github:,
      saved_copy:,
      ai: nil,
      apply: false,
      checker: Checker.new,
      out: $stdout
    )
      @site = site
      @state = state
      @proposals = proposals
      @questions = Questions.new(ai, state, github) if ai
      @apply = apply
      @checker = checker
      @github = github
      @out = out
      @counts = Hash.new(0)
      @decisions = Decisions.new(refused: refused, saved_copy: saved_copy, counts: @counts, out: out)
    end

    # @param ids [Array<Integer>] the projects to do; if none, the next ones
    #   with a badge; see NextProjects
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

      NextProjects.choose(@site, @state, limit)
    end

    def fix_project(data)
      project = ProjectData.new(data)
      @counts[:projects] += 1
      say "Project #{data['id']} (#{data['name'].to_s.squish.truncate(60)})"
      attempt(project)
      @state.checked!(data['id'])
      @state.save
    ensure
      @github.clear # Its clones can be large
    end

    # Don't let one project's strange data stop us, or we'd stop there every
    # day. So report it and go on. If it's our own problem (e.g., Heroku or
    # the disk), do stop.
    def attempt(project)
      make(changes(project, Finder.new(project, checker: @checker, github: @github)))
    rescue Site::Error, Ai::Error, Worker::Error, SystemCallError
      raise
    rescue StandardError => e
      @counts[:errors] += 1
      say " Skipped after an error: #{e.class}: #{e.message.truncate(200)} (#{e.backtrace&.first})"
    end

    # Show and record proposed changes and, if we were asked to, make them.
    def make(changes)
      ChangeText.lines(changes).each { |line| say line }
      return if changes.empty?

      @proposals.add(changes)
      @site.replace_links(changes.map { |change| change.first(4) }).each { |line| say " #{line}" } if @apply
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
        say " #{url} #{note}" if note
        note.nil?
      end
    end

    # @return [Array<Array>] with the values that ChangeFile::HEADERS names
    def changes(project, finder)
      home_page = HomePage.new(project, finder, @checker).changes
      @counts[:replaced] += 1 if home_page.any?
      note = home_page.any? ? 'and GitHub has a new one' : 'so its owner must fix it'
      urls = broken_links(project, note)
      home_page + replacements(project, finder, urls)
    end

    # Use our rules, then ask the AI about the rest.
    def replacements(project, finder, urls)
      found = urls.index_with { |url| finder.find(url) }.compact
      changes = found.to_h { |url, replacement| [url, @decisions.replace(project, url, replacement)] }.compact_blank
      changes.values.flatten(1) +
        ask(project, finder, urls - found.keys, found.slice(*changes.keys).transform_values(&:url))
    end

    # @param found [Hash{String=>String}] what the rules found, old => new
    def ask(project, finder, urls, found)
      return [] if urls.empty?
      return urls.flat_map { |url| @decisions.not_found(url, :not_found, 'no rule found a replacement') } unless @questions
      return repository_gone(urls) if finder.project_repo_gone?

      say " Asking the AI about #{urls.size} link(s)"
      answers = @decisions.note_repeats(@questions.answers(project, finder, urls, found))
      urls.flat_map { |url| @decisions.use_answer(project, finder, url, answers[url]) }
    end

    # @return [Array] nothing
    def repository_gone(urls)
      @counts[:repository_gone] += urls.size
      say " Its repository is gone, so we won't ask the AI about #{urls.size} link(s)"
    end

    # @return [Array] nothing, so callers can return what we return
    def say(text)
      @out.puts text
      []
    end
  end
end
