# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # A file of questions about a project's broken links, which an AI fills
  # in. Questions and answers are in the same place, in plain text, so it
  # can't easily match an answer to the wrong question, and we notice if it
  # does: each answer has its own placeholder, and we ignore any block whose
  # number or old URL isn't what we wrote.
  class Worksheet
    # @!attribute url [String] the broken URL
    # @!attribute citations [Array<Hash{String=>String}>] each answer citing it
    # @!attribute notes [Hash{String=>String}] what we learned about it
    Question = Data.define(:url, :citations, :notes)

    # @!attribute url [String, nil] the new URL, nil if there's none
    # @!attribute why [String, nil]
    # @!attribute problem [String, nil] why we can't use this answer
    Answer = Data.define(:url, :why, :problem)

    NOT_ANSWERED = 'not answered'
    BLOCK = /^(?==== LINK )/
    MAX_VALUE = 1000 # characters
    MAX_ANSWER = 2000

    # @param facts [Hash{String=>String}] about the whole project
    # @param questions [Array<Question>]
    def initialize(facts, questions)
      @facts = facts
      @questions = questions
    end

    # @return [String] the file for the AI to fill in
    def text
      blocks =
        @questions.each_with_index.map do |question, index|
          citations = question.citations.flat_map { |citation| ['cited by:', *lines(citation, '  ')] }
          todo = "TODO-#{index + 1}"
          [header(index), "old: #{question.url}", *citations, *lines(question.notes), "new: #{todo}", "why: #{todo}"].join("\n")
        end
      "#{[lines(@facts).join("\n"), *blocks].join("\n\n")}\n"
    end

    # @param filled [String, nil] the file, after the AI filled it in
    # @return [Hash{String=>Answer}] broken URL => its answer
    def answers(filled)
      # Control characters could do odd things to a terminal that shows them.
      text = filled.to_s.scrub.tr("\u0000-\u0009\u000b-\u001f\u007f", ' ')
      blocks = text.split(BLOCK).map { |block| block.lines.map(&:strip) }.group_by(&:first)
      @questions.each_with_index.to_h { |question, index| [question.url, answer(question, index, blocks[header(index)])] }
    end

    private

    def header(index)
      "=== LINK #{index + 1}: #{File.basename(@questions[index].url).truncate(60)} ==="
    end

    # Each value must stay on its own line, so a project's text can't add a
    # line that looks like one of ours.
    def lines(values, indent = '')
      values.map { |name, value| "#{indent}#{name}: #{value.to_s.squish.truncate(MAX_VALUE)}" }
    end

    def answer(question, index, blocks)
      return unusable("the AI's file doesn't have it exactly once") unless blocks&.one?

      todo = "TODO-#{index + 1}"
      old, new, why = %w[old new why].map { |name| value(blocks.first, name).to_s }
      why = why.delete_prefix(todo)
      return unusable('the AI changed the question') if old != question.url
      return unusable(NOT_ANSWERED) if new == todo
      return Answer.new(url: nil, why: why, problem: nil) if new == 'NONE'
      return unusable("the AI's answer isn't just a URL") unless new.match?(%r{\Ahttps?://\S+\z})

      Answer.new(url: new, why: why, problem: nil)
    end

    # @return [String, nil] nil unless exactly one line has this name
    def value(block, name)
      found = block.select { |line| line.start_with?("#{name}:") }
      found.first.delete_prefix("#{name}:").strip.truncate(MAX_ANSWER) if found.one?
    end

    def unusable(problem)
      Answer.new(url: nil, why: nil, problem: problem)
    end
  end
end
