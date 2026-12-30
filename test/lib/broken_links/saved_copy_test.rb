# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'

class BrokenLinksSavedCopyTest < ActiveSupport::TestCase
  ZEPHYR = 'https://docs.zephyrproject.org/latest'
  # Real cases, judged by hand: the old URL, the new one, the words in the
  # saved copy and in the new page, how much they shared, and whether we
  # should accept the new one.
  KNOWN = [
    ['https://openlineage.io/docs/getting-started', 'https://openlineage.io/getting-started/', 887, 991, 0.82, true],
    [
      'https://www.zephyrproject.org/community/community-guidelines',
      'https://www.zephyrproject.org/community-guidelines/', 1003, 1086, 0.81, true
    ],
    ["#{ZEPHYR}/application/index.html", "#{ZEPHYR}/develop/application/index.html", 4, 6331, 0, true], # Useless copy
    ['http://docs.zephyrproject.org/security/security-overview.html', "#{ZEPHYR}/security/reporting.html", 4940, 1317, 0.05, false],
    ['https://www.zephyrproject.org/downloads', "#{ZEPHYR}/releases/index.html", 289, 1146, 0.03, false]
  ].freeze

  setup { @worker = BrokenLinks::Worker.new(Rails.root.join("tmp/broken_links_saved_copy_test_#{Process.pid}").to_s) }
  teardown do
    @worker.stop
    FileUtils.rm_rf(Rails.root.glob("tmp/broken_links_saved_copy_test_#{Process.pid}*"))
  end

  # Stands in for the network
  def evidence(pages)
    Object.new.tap { |fake| fake.define_singleton_method(:get_body) { |url| pages[url]&.b&.freeze } }
  end

  def words(prefix, count) = Array.new(count) { |n| "#{prefix}#{n}" }

  def page(words) = "<nav>#{words('menu', 99).join(' ')}</nav><main><p>#{words.join('</p><p>')}</p></main>"

  # @param saved [Hash] what the archive says about its newest copy
  def shared(old, new, old_page, new_page, saved = {})
    copy = { status: '200', url: "http://web.archive.org/web/20200102030405/#{old}" }.merge(saved)
    pages = {
      "https://archive.org/wayback/available?url=#{CGI.escape(old)}" => { archived_snapshots: { closest: copy } }.to_json,
      "https://web.archive.org/web/20200102030405id_/#{old}" => old_page, new => new_page
    }
    BrokenLinks::SavedCopy.new(@worker, evidence: evidence(pages)).shared_text(old, new)
  end

  test 'known answers' do
    KNOWN.each do |old, new, *sizes, part, accept|
      same = words('same', (sizes.min * part).round)
      old_page, new_page = sizes.each_with_index.map { |size, n| page(same + words("other#{n}x", size - same.size)) }
      result = shared(old, new, old_page, new_page)
      assert_equal accept, result.nil? || result >= BrokenLinks::SavedCopy::MIN_SHARED, "#{old} #{result}"
      assert_in_delta part, result, 0.01 if result
    end
  end

  test "if there's nothing to compare, we can't tell" do
    old, new = KNOWN.first
    text = page(words('é', 60))
    assert_in_delta 1.0, shared(old, new, text, text)
    assert_nil shared(old, new, text, nil)
    assert_nil shared(old, new, nil, text)
    assert_nil shared(old, new, text, text, status: '404')
    assert_nil shared(old, new, text, text, url: "https://evil.example.com/web/20200102030405/#{old}")
    assert_nil shared('https://github.com/our/tool/wiki', new, text, text)
    [nil, '{}', '<html>'].each do |answer|
      fake = Object.new.tap { |f| f.define_singleton_method(:get_body) { |_url| answer } }
      assert_nil BrokenLinks::SavedCopy.new(@worker, evidence: fake).shared_text(old, new)
    end
  end
end
