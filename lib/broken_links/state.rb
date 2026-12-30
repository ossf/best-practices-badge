# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # What we remember between runs, in a JSON file, so each run continues
  # where the last one stopped, and doesn't repeat slow questions to the AI.
  class State
    KEYS = %w[checked answers].freeze
    ANY_PROJECT = 'any'

    # @param file [String] its pathname; it needn't exist yet
    # @param today [Date]
    # @param keep_days [Integer] how long to believe what we remember
    def initialize(file, today: Time.now.utc.to_date, keep_days: 30)
      @file = file
      @today = today
      @keep_days = keep_days
      saved = File.exist?(file) ? JSON.parse(File.read(file)) : {}
      @data = KEYS.index_with { |key| saved.fetch(key, {}) }
    end

    def save
      File.write("#{@file}.new", JSON.pretty_generate(@data))
      File.rename("#{@file}.new", @file) # So stopping us can't damage it
    end

    # @return [String, nil] the date (ISO 8601), nil if we never checked it
    def checked_on(project_id)
      @data['checked'][project_id.to_s]
    end

    def checked?(project_id)
      recent?(checked_on(project_id))
    end

    def checked!(project_id)
      @data['checked'][project_id.to_s] = @today.iso8601
    end

    # @return [Worksheet::Answer, nil] the AI's recent answer about this URL
    def answer(project_id, url)
      saved = @data['answers']["#{project_id} #{url}"]
      Worksheet::Answer.new(url: saved['url'], why: saved['why'], problem: nil) if saved && recent?(saved['date'])
    end

    # Where a page went doesn't depend on who cites it, so if we learn that,
    # remember it for every project. If there's no replacement, that can
    # depend on what the project said about the page, so it's only for that one.
    def save_answer(project_id, url, answer)
      saved = { 'url' => answer.url, 'why' => answer.why, 'date' => @today.iso8601 }
      @data['answers']["#{project_id} #{url}"] = saved
      @data['answers']["#{ANY_PROJECT} #{url}"] = saved if answer.url
    end

    private

    def recent?(date)
      date.present? && @today - Date.iso8601(date) < @keep_days
    end
  end
end
