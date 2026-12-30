# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Check links as the site does, but remember more about each answer.
  class Checker
    # @!attribute status [Symbol] what LinkChecker#url_status returned
    # @!attribute final_url [String, nil] where any redirects led
    # @!attribute not_there [Boolean] true if a server said the page isn't
    #   there (404 or 410) both times we asked, false if we merely got no answer
    # @!attribute content_type [String, nil] what the last server said the
    #   page is, e.g., "text/html"
    Answer =
      Data.define(:status, :final_url, :not_there, :content_type) do
        def initialize(content_type: nil, **) = super
      end

    # A LinkChecker for one URL
    class Tracer < LinkChecker
      # @return [Answer]
      def answer(url)
        status = url_status(url)
        Answer.new(status: status, final_url: @final_url, not_there: @not_there || false, content_type: @content_type)
      end

      private

      def perform_request(url, limit, headers)
        @final_url = url
        super
      end

      def http_link_check(...)
        super.tap { |response| @content_type = response.content_type }
      end

      def confirm_not_there(url)
        super.tap { |status| @not_there = status == :fail }
      end
    end

    THREADS = 8

    def initialize
      @answers = {}
      @stopped_hosts = {} # Hosts that told us to slow down (see LinkChecker)
    end

    # @param url [String]
    # @return [Answer]
    def [](url)
      @answers[url] ||= Tracer.new(stopped_hosts: @stopped_hosts).answer(url)
    end

    # @return [Boolean] false if known-good sites fail, so our own network
    #   is probably the problem
    def network_ok?
      ProjectLinkChecking::LINK_CANARY_URLS.all? { |url| self[url].status == :ok }
    end

    # Check URLs, different hosts in parallel but each host one at a time.
    # @param urls [Enumerable<String>] normalized URLs
    # @return [Array<String>] the URLs that failed
    def failures(urls)
      hosts = Queue.new
      urls.group_by { |url| Addressable::URI.parse(url).host }.each_value { |group| hosts << group }
      hosts.close
      Array.new(THREADS) do
        # Only a command-line script uses this, never the web server.
        # rubocop:disable-next ThreadSafety/NewThread
        Thread.new do
          while (group = hosts.pop) do group.each { |url| self[url] } end
        end
      end.each(&:join)
      urls.select { |url| self[url].status == :fail }
    end
  end
end
