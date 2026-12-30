# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'net/http'

module BrokenLinks
  # What only GitHub's API can tell us about a repository, e.g., whether it's
  # archived. (If so, it can't support an answer about what the project does
  # now.) We ask at most twice per project, because its limit is 60 an hour.
  module GithubStatus
    # @param name [String] OWNER/REPO
    # @return [String, nil] a description, nil if we can't tell
    def self.of(name)
      data = data(name)
      return unless data

      "#{data['archived'] ? 'ARCHIVED (read-only, so nobody works on it there)' : 'active'}; last push #{data['pushed_at']}"
    end

    # @param name [String] OWNER/REPO
    # @return [Hash, nil] what GitHub says about it, nil if we can't tell
    def self.data(name)
      response = Net::HTTP.get_response(URI("https://api.github.com/repos/#{name}"))
      JSON.parse(response.body) if response.is_a?(Net::HTTPSuccess)
    rescue SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError
      nil
    end
  end
end
