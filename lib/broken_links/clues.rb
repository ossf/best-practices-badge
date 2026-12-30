# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # What Git says about a broken link to a file in a GitHub repository, to
  # help us, and an AI, learn where it went.
  class Clues
    MAX_LINKS = 20
    MAX_SIMILAR = 10
    MAX_TEXT = 500
    NEVER_THERE =
      "this path was never in the default branch's history, so it didn't move. " \
      'Answer NONE unless another page clearly shows that the answer is true.'

    # @return [String, nil] OWNER/REPO, nil if the link isn't to one
    attr_reader :name

    # @param github [Github]
    # @param name [String, nil] OWNER/REPO
    # @param path [String, nil] nil if the link isn't to a file or directory
    def initialize(github, name, path)
      @github = github
      @name = name
      @path = path
    end

    # @return [Hash{String=>String}] for a Worksheet
    def notes
      return {} unless @path
      return { 'git' => NEVER_THERE } if @github.never_there?(@name, @path)

      # Its last entry can be empty even if the path was there, e.g., if it
      # was renamed too often.
      facts = commit ? commit.facts.merge('that commit added links to' => links.first(MAX_LINKS).join(' ')) : {}
      facts.merge(last_text).merge('files there now with similar names' => similar.join('; ')).compact_blank
    end

    # Links in the message of the commit that removed the file, or in lines
    # that commit added. They're strong evidence of where it went.
    # @return [Array<String>]
    def links
      commit ? @github.added_links(@name, commit) : []
    end

    private

    # Projects often replace a document with a note that says where it went,
    # and later remove that. We don't accept a site merely because it links
    # there (see Scope), since most documents link to many unrelated sites.
    # @return [Hash{String=>String}] for a Worksheet
    def last_text
      return {} unless commit && MovedPath::DOCUMENT_EXTENSION.match?(@path)

      text = @github.last_text(@name, commit, @path).to_s
      { 'it last said' => text.truncate(MAX_TEXT), 'it last linked to' => text.scan(Github::LINK).uniq.first(MAX_LINKS).join(' ') }
    end

    def commit
      @github.removed_by(@name, @path) if @path
    end

    # @return [Array<String>] paths whose name includes the old one's name
    #   or the reverse, ignoring punctuation and any extension. It's empty if
    #   there are so many that they'd be no help.
    def similar
      old = simple_name(@path)
      return [] if old.length < 4

      found =
        @github.paths(@name).keys.select do |path|
          name = simple_name(path)
          name.length >= 4 && (name.include?(old) || old.include?(name))
        end
      found.size > MAX_SIMILAR ? [] : found
    end

    def simple_name(path)
      File.basename(path, '.*').downcase.delete('-_. ')
    end
  end
end
