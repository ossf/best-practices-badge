# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Compare a proposed page with the Internet Archive's copy of the old one,
  # to notice pages that merely sound right. We never link to those copies.
  module SavedCopy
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
    NOT_CONTENT = 'script, style, nav, header, footer'

    # GitHub's pages are mostly not their files' text, and Git tells us more
    # about those, so we don't compare them.
    # @param evidence [Evidence] what gets pages; it limits size and time,
    #   and refuses private addresses
    # @return [Float, nil] how much of the shorter page's text is in the
    #   other one, from 0 to 1; nil if we can't tell
    def self.shared_text(old_url, new_url, evidence: Evidence.new(nil))
      return if Finder::GITHUB_URL.match?(old_url)

      copy = copy_url(evidence.get_body("#{AVAILABLE}#{CGI.escape(old_url)}"))
      old = phrases(evidence.get_body(copy)) if copy
      new = phrases(evidence.get_body(new_url)) if old
      (old & new).size.fdiv([old.size, new.size].min) if new
    end

    # @param json [String, nil] the Internet Archive's answer
    # @return [String, nil] where its newest copy is, as the site sent it
    def self.copy_url(json)
      copy = JSON.parse(json.to_s).dig('archived_snapshots', 'closest')
      return unless copy && copy['status'] == '200' && TIME.match?(copy['url'])

      # "id_" asks for the page without the archive's own additions
      copy['url'].sub(TIME, '\0id_').sub('http:', 'https:')
    rescue JSON::ParserError
      nil
    end
    private_class_method :copy_url

    # @param html [String, nil]
    # @return [Set<Array<String>>, nil] every PHRASE words in a row, nil if
    #   there's too little text
    def self.phrases(html)
      page = Nokogiri::HTML(html.to_s.dup.force_encoding(Encoding::UTF_8).scrub)
      page.css(NOT_CONTENT).remove
      # Keep words apart that only tags separate
      text = (page.at_css('main, article') || page).xpath('.//text()').map(&:text).join(' ')
      words = text.downcase.scan(WORD)
      words.each_cons(PHRASE).to_set if words.size >= MIN_WORDS
    end
    private_class_method :phrases
  end
end
