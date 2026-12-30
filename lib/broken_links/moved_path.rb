# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Decide where a file or directory in a repository is now.
  class MovedPath
    # Names that say little, so another file with that name may be unrelated
    GENERIC_NAME = /\A(?:readme|index|main|setup|config|package|license|licence|copying|makefile|__init__)\b/i

    # Documents about a whole project. The same name elsewhere (e.g., in
    # packages/foo/) is about only part of it.
    PROJECT_DOCUMENT =
      /\A(?:contributing|security|change-?log|changes|news|code[_-]of[_-]conduct|governance|maintainers|dco|support|roadmap)\b/i
    PROJECT_DOCUMENT_DIRECTORY = /\A(?:\.|\.github|docs?)\z/i

    # Other projects' files, or files that aren't about the project
    UNRELATED_DIRECTORY =
      %r{(?:\A|/)(?:vendor|third[_-]?party|node_modules|external|deps|examples?|templates?|tests?|testdata|fixtures)/}i

    # @param github [Github]
    def initialize(github)
      @github = github
    end

    # @param name [String] OWNER/REPO
    # @param kind [String] "blob" or "tree"
    # @return [Array(String, String), nil] the path now, and how we know
    def find(name, kind, path)
      type = @github.paths(name)
      same_kind = type.keys.select { |other| type[other] == kind }
      same_path = same_kind.select { |other| other.casecmp?(path) }
      return [same_path.first, 'same path, but another branch or letter case'] if same_path.one?

      renamed = @github.renamed_path(name, path)
      return [renamed, "a rename in Git's history"] if type[renamed] == kind

      named = same_name(same_kind, path)
      [named, 'the only file with that name'] if named
    end

    private

    def same_name(paths, path)
      name = File.basename(path)
      return if GENERIC_NAME.match?(name)

      found = paths.select { |other| File.basename(other).casecmp?(name) }
      return unless found.one?
      return if UNRELATED_DIRECTORY.match?(found.first) && !UNRELATED_DIRECTORY.match?(path)
      return if PROJECT_DOCUMENT.match?(name) && !PROJECT_DOCUMENT_DIRECTORY.match?(File.dirname(found.first))

      found.first
    end
  end
end
