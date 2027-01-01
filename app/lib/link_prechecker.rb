# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'concurrent/executor/thread_pool_executor'

# While someone edits a form, quietly check its links in the background, so
# that the check after a save finds the working ones in LinkChecker's shared
# cache. This only saves time, so we skip it whenever it might slow down the
# site. See docs/broken_link_checking_plan.md, "The pre-check".
module LinkPrechecker
  ENABLED = ENV['BADGEAPP_LINK_PRECHECK'] != 'false'

  # One thread, so it does only one thing at a time. The thread starts when
  # it's needed. If this many forms are already waiting, we skip new ones.
  # This must run in the web process, because that's where the cache is;
  # solid_queue's jobs run in another process.
  POOL = Concurrent::ThreadPoolExecutor.new(
    name: 'link-prechecker', min_threads: 0, max_threads: 1, max_queue: 10, fallback_policy: :discard
  )

  # Seconds to pause before each justification and link, so that we use only
  # a little of the CPU even if every site answers at once.
  PAUSE = 0.05

  # Seconds to spend requesting one form's links
  MAX_DURATION = 60

  module_function

  # Pre-check a form's links soon, unless we did so recently or we're busy.
  # This is quick: finding the links is slow (it renders markdown), so
  # the thread does that too.
  # @param form [String] identifies the project and the form
  # @param texts [Array<String, nil>] the form's justifications and base URLs
  # @return [void]
  def enqueue(form, texts)
    key = "link-prechecker/#{form}"
    return if !ENABLED || Rails.cache.exist?(key)
    return unless POOL.post(texts.grep(LinkChecker::POSSIBLE_LINK)) { |possible| check(possible) }

    # The cached links don't suffice to prevent repeats, because we don't
    # cache a link that's broken or that we can't check.
    Rails.cache.write(key, true, expires_in: LinkChecker::URL_STATUS_CACHE_TTL)
  end

  # Check the links in these texts. This runs in POOL's thread, and must not
  # use the database: the web threads need the connections.
  # @param texts [Array<String>] justifications and base URLs
  # @return [void]
  def check(texts)
    urls = map_slowly(texts) { |text| LinkChecker.urls_in_justification(text).keys }.flatten.uniq
    checker = LinkChecker.new(
      retries: 0, max_total_duration: MAX_DURATION,
      skip_dead_sites: true, cache: LinkChecker.shared_status_cache(urls)
    )
    map_slowly(urls) { |url| checker.url_status(url) }
  rescue StandardError => e
    Rails.logger.error("Link pre-check failed: #{e.class} #{e.message}")
  end

  # Like items.map, but pause before each item.
  def map_slowly(items)
    items.map do |item|
      sleep(PAUSE)
      yield item
    end
  end
end
