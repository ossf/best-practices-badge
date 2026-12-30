# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Compare a proposed page with the Internet Archive's copy of the old one,
  # to notice pages that merely sound right. We never link to those copies.
  class SavedCopy
    # Refuse a page if it shares less than this with the old one. In 8 real
    # cases from December 2026 that we could compare and judged by hand, the
    # right page shared 81% to 95% in 5, and the wrong page 3% to 5% in 2, so
    # anything from 10% to 80% would sort those the same way. We use the
    # middle, since we have no cases there. The other case was a right page
    # that had been rewritten; it shared 0%, so we'll refuse some right pages.
    # That's okay: a person can still use them, but no person checks what we
    # accept.
    MIN_SHARED = 0.5

    # With fewer words than this, a page tells us nothing. Two of the saved
    # copies had only 4 (they said that the page had moved). The shortest
    # real page had 184.
    MIN_WORDS = 50

    PHRASE = 3 # words; most pages in the same language share single words

    AVAILABLE = 'https://archive.org/wayback/available?url='
    TIME = %r{\Ahttps?://web\.archive\.org/web/\d+(?=/)}
    WORD = /[[:alnum:]]+/
    SECONDS = 30 # to parse a page

    # @param worker [Worker] what parses pages
    # @param evidence [Evidence, nil] what gets pages; it limits size and
    #   time, and refuses private addresses. By default, use a new one each
    #   time, since it remembers every page.
    def initialize(worker, evidence: nil)
      @worker = worker
      @evidence = evidence
    end

    # GitHub's pages are mostly not their files' text, and Git tells us more
    # about those, so we don't compare them.
    # @return [Float, nil] how much of the shorter page's text is in the
    #   other one, from 0 to 1; nil if we can't tell
    def shared_text(old_url, new_url)
      return if Finder::GITHUB_URL.match?(old_url)

      evidence = @evidence || Evidence.new(nil)
      copy = copy_url(evidence.get_body("#{AVAILABLE}#{CGI.escape(old_url)}"))
      old = phrases(evidence.get_body(copy)) if copy
      new = phrases(evidence.get_body(new_url)) if old
      (old & new).size.fdiv([old.size, new.size].min) if new
    end

    private

    # @param json [String, nil] the Internet Archive's answer
    # @return [String, nil] where its newest copy is, as the site sent it
    def copy_url(json)
      copy = JSON.parse(json.to_s).dig('archived_snapshots', 'closest')
      return unless copy && copy['status'] == '200' && TIME.match?(copy['url'])

      # "id_" asks for the page without the archive's own additions
      copy['url'].sub(TIME, '\0id_').sub('http:', 'https:')
    rescue JSON::ParserError
      nil
    end

    # @param html [String, nil]
    # @return [Set<Array<String>>, nil] every PHRASE words in a row, nil if
    #   there's too little text
    def phrases(html)
      return if html.blank?

      page = html.dup.force_encoding(Encoding::UTF_8).scrub
      words = @worker.ask({ do: 'text', html: page }, SECONDS)['text'].to_s.downcase.scan(WORD)
      words.each_cons(PHRASE).to_set if words.size >= MIN_WORDS
    end
  end
end
