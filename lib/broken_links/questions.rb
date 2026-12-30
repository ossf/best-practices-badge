# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Ask the AI about all of a project's links that our rules can't fix, at
  # once, so it needs to learn about the project only once.
  class Questions
    # The more there are, the easier it is to mix them up or forget some
    MAX_LINKS = 15
    MAX_CLONES = 4

    # @param ai [Ai]
    # @param state [State] where to save answers
    # @param github [Github]
    def initialize(ai, state, github)
      @ai = ai
      @state = state
      @github = github
    end

    # @param project [ProjectData]
    # @param finder [Finder]
    # @param urls [Array<String>] broken URLs
    # @param found [Hash{String=>String}] broken URL => new one, for those that
    #   our rules fixed
    # @return [Hash{String=>Worksheet::Answer}] broken URL => answer
    def answers(project, finder, urls, found)
      answers = urls.index_with { |url| earlier_answer(project, finder, url) }.compact
      (urls - answers.keys).each_slice(MAX_LINKS) do |some|
        known = found.merge(answers.transform_values(&:url).compact)
        new_answers = ask(project, finder, some, known)
        new_answers.each { |url, answer| @state.save_answer(project['id'], url, answer) unless answer.problem }
        @state.save
        answers.merge!(new_answers)
      end
      answers
    end

    private

    # Use an answer for another project only if we'd accept it for this one.
    def earlier_answer(project, finder, url)
      answer = @state.answer(project['id'], url)
      return answer if answer

      answer = @state.answer(State::ANY_PROJECT, url)
      answer if answer && finder.problem(answer.url, url).nil?
    end

    # @param known [Hash{String=>String}] broken URL => new one, so far
    def ask(project, finder, urls, known)
      repository = finder.project_repo_name
      clones = clones([repository, *urls.map { |url| finder.clues(url).name }])
      worksheet = Worksheet.new(facts(project, repository, clones, known), urls.map { |url| question(project, finder, url) })
      worksheet.answers(@ai.fill_in(worksheet.text, links: urls.size, clones: clones.values))
    end

    # @return [Hash{String=>String}] OWNER/REPO => directory
    def clones(names)
      names.compact.uniq.first(MAX_CLONES).index_with { |name| @github.shared_clone(name) }.compact
    end

    # @param clones [Hash{String=>String}] see clones
    def facts(project, repository, clones, known)
      {
        'project' => project['name'], 'website' => project['homepage_url'], 'repository' => project['repo_url'],
        'repository status' => repository && GithubStatus.of(repository),
        'clones' => clones.map { |name, directory| "#{Ai.clone_name(directory)} has https://github.com/#{name}" }.join('; '),
        'already found' => known.map { |old, new| "#{old} is now #{new}" }.join('; ')
      }.compact_blank
    end

    def question(project, finder, url)
      citations = project.link_locations[url].keys.map { |field| citation(project, field) }
      Worksheet::Question.new(url: url, citations: citations, notes: finder.clues(url).notes)
    end

    def citation(project, field)
      name = field.to_s.delete_suffix('_justification').to_sym
      criterion = Criteria[Criteria.get_levels(name).first][name]
      {
        'question' => CGI.unescapeHTML(ActionController::Base.helpers.strip_tags(criterion.description)),
        'answer' => "#{name} is #{project.status_name(name)}", 'its text' => project[field]
      }
    end
  end
end
