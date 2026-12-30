# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Decide what to do about each broken link, and count and report that.
  # Each method returns changes with the values that ChangeFile::HEADERS
  # names, so there are none if we leave the link alone.
  class Decisions
    # @param refused [ChangeFile] where to put replacements that we refused
    # @param saved_copy [#shared_text] see SavedCopy
    # @param counts [Hash{Symbol=>Integer}] what to add to
    # @param out [IO] where to report
    def initialize(refused:, saved_copy:, counts:, out:)
      @refused = refused
      @saved_copy = saved_copy
      @counts = counts
      @out = out
    end

    # Replace a link unless an old copy of its page shows that the new page
    # says something else.
    # @param project [ProjectData]
    # @param url [String] the broken URL
    # @param replacement [Finder::Replacement]
    # @return [Array<Array>]
    def replace(project, url, replacement)
      shared = @saved_copy.shared_text(url, replacement.url)
      return changes(project, url, replacement) unless shared

      note = "shares #{(shared * 100).floor}% of its text with an old copy"
      return refuse(project, url, replacement, "it #{note}") if shared < SavedCopy::MIN_SHARED

      changes(project, url, replacement.with(reason: "#{replacement.reason}; #{note}"))
    end

    # @param finder [Finder]
    # @param answer [Worksheet::Answer] what the AI said about this URL
    # @return [Array<Array>]
    def use_answer(project, finder, url, answer)
      return not_found(url, :unanswered, answer.problem) if answer.problem
      return not_found(url, :none, "the AI found no replacement: #{answer.why}") unless answer.url

      replacement = Finder::Replacement.new(url: answer.url, reason: "found by AI: #{answer.why}", same_page: false)
      problem = finder.problem(answer.url, url)
      problem ? refuse(project, url, replacement, problem) : replace(project, url, replacement)
    end

    # One new page for several old ones can be right (e.g., pyproject.toml
    # replaced several files), but it can also mean that the AI is guessing.
    # @return [Hash] the same answers
    def note_repeats(answers)
      answers.values.filter_map(&:url).tally.each do |url, count|
        @out.puts " Please check: the AI gave #{url} for #{count} different links" if count > 1
      end
      answers
    end

    # @param count [Symbol] what to count it as
    # @return [Array]
    def not_found(url, count, why)
      @counts[count] += 1
      @out.puts " #{url}: #{why}"
      []
    end

    private

    # @param problem [String] why we refuse it
    # @return [Array]
    def refuse(project, url, replacement, problem)
      reason = "#{problem} (#{replacement.reason})"
      @refused.add(project.link_locations[url].map { |field, old| [project['id'], field, old, replacement.url, reason] })
      not_found(url, :refused, "we refused #{replacement.url} because #{reason}")
    end

    def changes(project, url, replacement)
      @counts[:replaced] += 1
      project.link_locations[url].map do |field, old|
        new = replacement.same_page ? "#{replacement.url}#{old[/#.*/]}" : replacement.url
        [project['id'], field, old, new, replacement.reason]
      end
    end
  end
end
