# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # A Git commit, and what it did to files. "files" has [status, path, new
  # path if renamed] for each file it changed, where status is Git's (e.g.,
  # "D" or "R100").
  Commit = Data.define(:id, :date, :message, :files)

  # We reopen it so its constant is Commit's, not BrokenLinks's.
  class Commit
    # If a file was renamed to have one of these words, its purpose changed.
    NEW_PURPOSE = /(?:\A|[_.-])(?:tests?|examples?|templates?|old|deprecated|legacy|archived?)(?:[_.-]|\z)/i

    # What to tell an AI that's looking for a file this commit removed
    # @return [Hash{String=>String}] for a Worksheet
    def facts
      others = files.reject { |status, *_paths| status == 'D' }
      {
        'git' => "removed by commit #{id} (#{date}): #{message}",
        'that commit also changed' =>
          others.map { |status, *paths| "#{status.first} #{paths.join(' to ')}" }.join('; ')
      }
    end

    # @param path [String] a file or directory
    # @return [String, nil] what this commit surely renamed it to
    def renamed(path)
      file_rename(path) || directory_rename(path)
    end

    private

    def file_rename(path)
      status, _old, new_path = files.find { |_status, old, _new| old == path }
      new_path if new_path && same_document?(path, new_path, status)
    end

    # Did its content or its name (ignoring its extension and case) stay the
    # same? If not it may be a different document, e.g., setup.py is often
    # "renamed" to pyproject.toml.
    def same_document?(old_path, new_path, status)
      (status == 'R100' || stem(old_path) == stem(new_path)) && !new_purpose?(old_path, new_path)
    end

    def new_purpose?(old_path, new_path)
      NEW_PURPOSE.match?(File.basename(new_path)) && !NEW_PURPOSE.match?(File.basename(old_path))
    end

    def stem(path)
      File.basename(path, '.*').downcase
    end

    # A directory was renamed if everything left in it went to the same
    # place. One file is weak evidence unless the directory kept its name.
    def directory_rename(path)
      inside = files.select { |_status, old, _new| old.start_with?("#{path}/") }
      places = inside.map { |_status, old, new_path| new_path && new_directory(old.delete_prefix(path), new_path) }.uniq
      return unless places.one? && places.first.present?

      places.first if inside.many? || File.basename(places.first).casecmp?(File.basename(path))
    end

    def new_directory(rest, new_path)
      new_path.delete_suffix(rest) if new_path.end_with?(rest)
    end
  end
end
