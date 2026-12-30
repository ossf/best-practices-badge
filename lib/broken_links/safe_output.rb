# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Keep untrusted text (e.g., a project's name, or what a Git server said)
  # from controlling the terminal that shows it. We do this to the whole
  # program's output, so no message can forget to.
  module SafeOutput
    # Control characters except newline and tab, and those that change the
    # order in which text appears.
    UNSAFE = /[\p{Cc}\p{Bidi_Control}&&[^\n\t]]/

    # Clean everything that this program shows from now on.
    def self.install
      [$stdout, $stderr].each { |stream| stream.extend(self) }
      Warning.extend(Warnings)
    end

    # @return [String]
    def self.clean(text)
      text.to_s.dup.force_encoding(Encoding::UTF_8).scrub.gsub(UNSAFE, '?')
    end

    # "puts", "print", and "abort" all use this.
    def write(*texts)
      super(*texts.map { |text| SafeOutput.clean(text) })
    end

    # Ruby's "warn" writes to the real standard error stream without using
    # its "write" method.
    module Warnings
      def warn(message, **)
        super(SafeOutput.clean(message), **)
      end
    end
  end
end
