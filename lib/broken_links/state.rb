# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # What we remember between runs, in a JSON file, so each run continues
  # where the last one stopped, and doesn't repeat slow questions to the AI.
  class State
    KEYS = %w[checked retry no_answer answers].freeze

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

    def checked?(project_id)
      id = project_id.to_s
      recent?(@data['checked'][id]) || @data['retry'][id] == @today.iso8601
    end

    # @param retry_later [Boolean] true if we should check it again tomorrow
    def checked!(project_id, retry_later: false)
      @data[retry_later ? 'retry' : 'checked'][project_id.to_s] = @today.iso8601
    end

    # Record that a URL gave no answer. One time may be only an outage.
    # @return [Boolean] true if it also gave none on an earlier recent day
    def no_answer_again?(url)
      first = @data['no_answer'][url]
      return first != @today.iso8601 if recent?(first)

      @data['no_answer'][url] = @today.iso8601
      false
    end

    # @return [Worksheet::Answer, nil] the AI's recent answer about this URL
    def answer(project_id, url)
      saved = @data['answers']["#{project_id} #{url}"]
      Worksheet::Answer.new(url: saved['url'], why: saved['why'], problem: nil) if saved && recent?(saved['date'])
    end

    def save_answer(project_id, url, answer)
      @data['answers']["#{project_id} #{url}"] = { 'url' => answer.url, 'why' => answer.why, 'date' => @today.iso8601 }
    end

    private

    def recent?(date)
      date.present? && @today - Date.iso8601(date) < @keep_days
    end
  end
end
