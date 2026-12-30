# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'net/http'

module BrokenLinks
  # Is a GitHub repository archived? If so, it can't support an answer about
  # what the project does now. Git can't tell us, so we ask GitHub's API.
  # That's once per project, which its limit (60 an hour) allows.
  module GithubStatus
    # @param name [String] OWNER/REPO
    # @return [String, nil] a description, nil if we can't tell
    def self.of(name)
      response = Net::HTTP.get_response(URI("https://api.github.com/repos/#{name}"))
      return unless response.is_a?(Net::HTTPSuccess)

      data = JSON.parse(response.body)
      "#{data['archived'] ? 'ARCHIVED (read-only, so nobody works on it there)' : 'active'}; last push #{data['pushed_at']}"
    rescue SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError
      nil
    end
  end
end
