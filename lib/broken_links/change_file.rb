# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'csv'

module BrokenLinks
  # A file (TSV) of changes to make to links in projects' fields.
  class ChangeFile
    HEADERS = %w[project field old new reason].freeze

    # @param file [String] its pathname; we replace any such file
    def initialize(file)
      @file = file
      write([HEADERS], 'w')
    end

    # @param changes [Array<Array>] with the values that HEADERS names
    def add(changes)
      write(changes, 'a')
    end

    # @param directory [String] where a site's files are
    # @return [String, nil] the newest file of proposals there
    def self.newest(directory)
      Dir["#{directory}/proposals-*.tsv"].max # Their names have the time
    end

    # Read a file, which a human may have edited. It needs only the first
    # 4 columns.
    # @return [Array<Array>] see Project.replace_links
    def self.read(file)
      CSV.read(file, col_sep: "\t", headers: true).map do |row|
        id, *rest = row.fields.first(4)
        [Integer(id, 10), *rest]
      end
    end

    private

    def write(rows, mode)
      CSV.open(@file, mode, col_sep: "\t") { |tsv| rows.each { |row| tsv << row } }
    end
  end
end
