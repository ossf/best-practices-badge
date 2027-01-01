# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'optparse'

module BrokenLinks
  # The command line of script/fix_broken_links. Its mistakes can change the
  # production site, so we reject anything unclear instead of ignoring it.
  class Options
    class Error < StandardError; end

    DEFAULTS = {
      site: 'staging', limit: 5, days: 30, compartment: true,
      ai: true, ai_dir: ',broken-links/ai', timeout: 600
    }.freeze
    BANNER = <<~TEXT
      Usage: script/fix_broken_links [OPTION...] [PROJECT_ID...]
             script/fix_broken_links [--production] --apply-newest
             script/fix_broken_links [--production] --apply-file FILE

      Find broken links in these projects, and write proposed replacements to a file.
      With no PROJECT_ID, do the next projects with a badge, those never done first.
      It uses the staging site, and changes nothing there, unless you say otherwise.

      Examples:
        Find replacements for 3 projects not done yet, using staging; change nothing:
          script/fix_broken_links --limit 3
        After you review its proposals file, make those changes on staging:
          script/fix_broken_links --apply-newest
        Find replacements for 3 projects, and make them on PRODUCTION without review:
          script/fix_broken_links --production --limit 3 --apply
    TEXT
    # These make an earlier run's changes, so only --production goes with them
    EARLIER = %i[apply-file apply-newest].freeze

    # @param argv [Array<String>]
    # @return [Hash] DEFAULTS with what argv changes, :ids, and maybe :apply
    #   and :file (:newest, or a file's name); if it has :help, just show that
    # @raise [Error] if argv isn't clear
    def self.parse(argv)
      new.parse(argv)
    end

    def initialize
      @options = DEFAULTS.dup
      @parser = OptionParser.new(BANNER, 30)
      @parser.require_exact = true # Otherwise --app would mean --apply
      # Integer would read 010 as 8, and accept negative numbers
      @parser.accept(:count, /\A\d+\z/) { |text| Integer(text, 10) }
      add_site_options
      add_search_options
      add_ai_options
    end

    def parse(argv)
      given = {}
      ids = @parser.parse(argv, into: given)
      return @options if @options[:help]

      check_together(given.keys, ids)
      bad_id = ids.find { |id| !id.match?(/\A[1-9]\d*\z/) }
      raise Error, "Not a project ID: #{bad_id}" if bad_id

      @options.merge(ids: ids.map(&:to_i))
    rescue OptionParser::ParseError => e
      raise Error, e.message
    end

    private

    def add_site_options
      @parser.separator("\nWhich site:")
      flag('--production', 'Use www.bestpractices.dev, not staging.bestpractices.dev', site: 'production')
      @parser.separator("\nChanging the site (use at most one):")
      flag('--apply', 'Make each change when we find it, without your review', apply: true)
      flag('--apply-newest', "Find nothing; make the changes in the site's newest proposals file", file: :newest)
      value('--apply-file FILE', 'Find nothing; make the changes in FILE', :file, String)
    end

    def add_search_options
      @parser.separator("\nFinding replacements:")
      value('--limit N', 'With no PROJECT_ID, do at most N projects', :limit)
      value('--days N', "Reuse the AI's answers, and don't choose projects we did, for N days", :days)
      flag('--no-compartment', 'Run Git and parse web pages unprotected (the AI still needs compart)', compartment: false)
    end

    def add_ai_options
      @parser.separator("\nThe local AI, for links that our rules can't fix:")
      flag('--no-ai', "Don't use it", ai: false)
      value('--ai-dir DIR', 'Its workspace', :ai_dir, String)
      value('--ai-timeout SECONDS', 'Its time for each project, plus 2 minutes per link', :timeout)
      @parser.separator('')
      @parser.on('-h', '--help', 'Show this') { @options[:help] = @parser.to_s }
    end

    def flag(name, text, change)
      @parser.on(name, text) { @options.merge!(change) }
    end

    def value(name, text, key, type = :count)
      text += " (default #{DEFAULTS[key]})" if DEFAULTS.key?(key)
      @parser.on(name, type, text) { |given| @options[key] = given }
    end

    # Reject what we'd otherwise ignore
    def check_together(given, ids)
      earlier = given & EARLIER
      if earlier.any?
        others = given.without(earlier.first, :production).map { |name| "--#{name}" } + ids
        raise Error, "You can't use --#{earlier.first} with #{others.join(' ')}" if others.any?
      elsif ids.any? && given.include?(:limit)
        raise Error, "You can't use --limit with a PROJECT_ID"
      end
    end
  end
end
