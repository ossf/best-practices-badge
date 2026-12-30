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

    # More names that are surely documents, even without an extension
    OTHER_DOCUMENT = /\A(?:readme|licen[cs]e|copying)\z/i

    # Documents whose format (so their extension) may change
    DOCUMENT_EXTENSION = /\.(?:md|markdown|rst|txt|adoc|asciidoc|org)\z/i

    # GitHub uses an owner's shared copy of these. It also does that for
    # CONTRIBUTING, but answers often cite that for what one project requires,
    # and a shared copy may not say it.
    OWNER_WIDE = %r{\A(?:\.github/|docs/)?(?<stem>code_of_conduct|security|support|governance)(?:\.\w+)?\z}i

    # @param github [Github]
    def initialize(github)
      @github = github
    end

    # @param name [String] OWNER/REPO
    # @param kind [String] "blob" or "tree"
    # @return [Array(String, String), nil] the path now, and how we know
    def find(name, kind, path)
      same = same_path(name, kind, path)
      return [same, 'same path, but another branch or letter case'] if same

      type = @github.paths(name)
      same_kind = type.keys.select { |other| type[other] == kind }

      renamed = @github.renamed_path(name, path)
      return [renamed, "a rename in Git's history"] if type[renamed] == kind

      document = same_document(same_kind, path) if kind == 'blob'
      return [document, 'the same document, but another extension'] if document

      named = same_name(same_kind, path)
      [named, 'the only file with that name'] if named
    end

    # @return [String, nil] the only path that's the same, ignoring letter case
    def same_path(name, kind, path)
      found = @github.paths(name).select { |other, type| type == kind && other.casecmp?(path) }.keys
      found.first if found.one?
    end

    # Would GitHub use the owner's shared copy of this file, because the
    # repository has none?
    def owner_wide?(name, path)
      # If we couldn't get the paths, we don't know what it has.
      OWNER_WIDE.match?(path) && @github.paths(name).any? && owner_wide_files(name, path).empty?
    end

    # @param shared [String] the owner's repository named ".github"
    # @return [String, nil] its copy of the file
    def owner_file(shared, path)
      found = owner_wide_files(shared, path)
      found.first if found.one?
    end

    private

    # Files anywhere that GitHub would look for this one, with any extension
    def owner_wide_files(name, path)
      stem = OWNER_WIDE.match(path)[:stem]
      @github.paths(name).keys.select { |other| OWNER_WIDE.match(other)&.[](:stem)&.casecmp?(stem) }
    end

    # E.g., README is now README.md. Without an extension, only a well-known
    # name is surely a document (e.g., "run" may be a program, and run.md
    # is about it).
    def same_document(files, path)
      stem = path.sub(DOCUMENT_EXTENSION, '')
      return if stem == path && !known_document?(File.basename(path))

      found = files.select { |other| other.sub(DOCUMENT_EXTENSION, '').casecmp?(stem) }
      found.first if found.one?
    end

    def known_document?(name)
      PROJECT_DOCUMENT.match?(name) || OTHER_DOCUMENT.match?(name)
    end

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
