# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'

class LinkPrecheckerTest < ActiveSupport::TestCase
  GOOD = 'https://www.example.org/precheck-good'
  BAD = 'https://www.example.org/precheck-bad'
  TEXTS = ["See #{GOOD} and #{BAD}", nil, 'No link', GOOD].freeze
  POOL = LinkPrechecker::POOL

  setup do
    stub_link_check_dns
    keys = [GOOD, BAD].map { |url| LinkChecker.status_cache_key(url) }
    (keys + %w[link-prechecker/1 link-prechecker/2]).each { |key| Rails.cache.delete(key) }
    @good = stub_request(:get, GOOD).to_return(status: 200)
    @bad = stub_request(:get, BAD).to_return(status: 500)
  end

  # Enqueue TEXTS, even though tests normally turn this off.
  def enqueue(form)
    stub_const(LinkPrechecker, :ENABLED, true) { LinkPrechecker.enqueue(form, TEXTS) }
  end

  def finish
    Timeout.timeout(10) { sleep(0.01) until POOL.completed_task_count == POOL.scheduled_task_count }
  end

  test 'checks each link once in the background and shares successes' do
    2.times { enqueue('1') }
    finish
    assert_requested @good, times: 1
    assert_requested @bad, times: 1
    assert_equal({ GOOD => :ok }, LinkChecker.shared_status_cache([GOOD, BAD]))
  end

  test 'if too many forms are waiting, it skips new ones without waiting' do
    blocker = Queue.new
    waiting = 0
    waiting += 1 while waiting < 100 && POOL.post { blocker.pop }
    assert_equal 11, waiting # One is running
    enqueue('1')
    assert_not Rails.cache.exist?('link-prechecker/1') # So we'll try again
    blocker.close
    finish
    assert_not_requested @good
  ensure
    blocker.close # Even if an assertion failed, so later tests can use POOL
  end

  test 'does nothing if disabled' do
    POOL.stub(:post, ->(*) { flunk }) { LinkPrechecker.enqueue('1', TEXTS) }
    assert_not Rails.cache.exist?('link-prechecker/1')
  end

  test 'logs an error and keeps going' do
    logged = nil
    Rails.logger.stub(:error, ->(text) { logged = text }) do
      LinkChecker.stub(:urls_in_justification, ->(_) { raise ArgumentError, 'boom' }) do
        enqueue('1')
        finish
      end
    end
    assert_equal 'Link pre-check failed: ArgumentError boom', logged
    enqueue('2')
    finish
    assert_requested @good, times: 1
  end
end
