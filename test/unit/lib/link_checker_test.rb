# frozen_string_literal: true

# Copyright 2015-2026, the Linux Foundation, and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'
require 'minitest/mock'

# rubocop:disable-next Metrics/ClassLength
class LinkCheckerTest < ActiveSupport::TestCase
  setup { stub_link_check_dns('git.example.org', 'github.com') }

  test 'urls_in_justification finds the links readers see, and only those' do
    a = 'https://example.org/a'
    b = 'https://example.org/b'
    {
      nil => [], '' => [], 'No links' => [], "// #{a}" => [],
      "See #{a}." => [a], "(See #{a}_(x))." => ["#{a}_(x)"], "<#{a}.>" => ["#{a}."],
      "[text](#{a}.), *#{b}*, and #{a}" => ["#{a}.", b, a], "#{a}?q=1&r=2" => ["#{a}?q=1&r=2"],
      "See `#{a}`" => [], "[![badge](#{a})](#{b})" => [b], "<a href='#{a}'>" => [],
      "在[文件](#{a})中的" => [a], "#{a}；See" => ["#{a}%EF%BC%9BSee"],
      'www.example.org/x' => ['http://www.example.org/x'], 'HTTPS://example.org' => ['HTTPS://example.org'],
      '[mail](mailto:a@example.org)' => []
    }.each do |text, urls|
      assert_equal urls, LinkChecker.urls_in_justification(text).values, text
    end
  end

  test 'markers: format, strip, and covered URLs' do
    doc = 'https://www.example.org/doc'
    once = LinkChecker.format_broken_prefix("See #{doc}#intro and https://x.org/y.", doc, '2026-10-01')
    assert_equal(
      "// 🔗💥 Broken link (FAILED): <#{doc}>, detected 2026-10-01. " \
      "See #{doc}#intro and https://x.org/y.",
      once
    )
    # A marker covers its URL anywhere in that justification (the text
    # keeps the original), fragment or not; other URLs are still found.
    assert_equal({ 'https://x.org/y' => 'https://x.org/y' }, LinkChecker.urls_in_justification(once))
    twice = LinkChecker.format_broken_prefix(once, 'https://x.org/y', '2026-10-02')
    assert_empty LinkChecker.urls_in_justification(twice)
    assert_equal "See #{doc}#intro and https://x.org/y.", LinkChecker.strip_broken_link_markers(twice)
    assert_match LinkChecker::BROKEN_LINK_PREFIX_REGEX, twice
    assert_equal(
      "// 🔗💥 Broken link (FAILED): <#{doc}>, detected 2026-10-01.",
      LinkChecker.format_broken_prefix('', doc, '2026-10-01')
    )
  end

  test 'a marker at the end covers its URL but keeps the justification counting' do
    doc = 'https://example.org/doc'
    text = LinkChecker.format_broken_suffix("See #{doc} ", doc, '2026-10-01')
    assert_equal "See #{doc}\n\n// 🔗💥 Broken link (FAILED): <#{doc}>, detected 2026-10-01.", text
    assert_no_match LinkChecker::BROKEN_LINK_PREFIX_REGEX, text
    assert_empty LinkChecker.urls_in_justification(text)
    assert_equal "See #{doc}", LinkChecker.strip_broken_link_markers(text)
  end

  test 'normalize_url removes fragments and converts non-ASCII' do
    assert_equal 'https://x.org/doc', LinkChecker.normalize_url('https://x.org/doc#FOO')
    assert_equal(
      'https://xn--r8jz45g.jp/%E3%83%91?q=%C3%A9',
      LinkChecker.normalize_url('https://例え.jp/パ?q=é#frag')
    )
    [nil, '', 'ftp://x.org/f', 'https://exa mple.org/', 'https:///nohost'].each do |url|
      assert_nil LinkChecker.normalize_url(url), url.inspect
    end
  end

  test 'one fetch serves URLs that differ only in their fragment' do
    stub = stub_request(:get, 'https://www.example.org/doc').to_return(status: 200)
    checker = LinkChecker.new
    assert_equal :ok, checker.url_status('https://www.example.org/doc#FOO')
    assert_equal :ok, checker.url_status('https://www.example.org/doc#BAR')
    assert_requested stub, times: 1
  end

  test 'a URL that will not parse is inconclusive' do
    assert_equal :inconclusive, LinkChecker.new.url_status('https://exa mple.org/')
    # url_status normalizes first, so only this backstop sees such a URL.
    assert_not LinkChecker.new.send(:valid_http_url?, 'https://[::1]:badport/')
  end

  test 'only 404 and 410 fail; other 4xx are inconclusive without retries' do
    checker = LinkChecker.new(retries: 2)
    [400, 401, 403, 405, 407, 418, 451].each do |code|
      url = "https://www.example.org/refused-#{code}"
      stub = stub_request(:get, url).to_return(status: code)
      assert_equal :inconclusive, checker.url_status(url), code
      assert_requested stub, times: 1
    end
    stub_request(:get, 'https://www.example.org/gone').to_return(status: 410)
    assert_equal :fail, checker.url_status('https://www.example.org/gone')
  end

  test 'bot challenges are inconclusive, but 404 and 410 always fail' do
    anubis = 'techaro.lol-anubis-cookie-verification-347ddb4a=01a2c311; Path=/'
    challenges = [
      { 'cf-mitigated' => 'challenge' }, { 'x-amzn-waf-action' => 'captcha' }, { 'Set-Cookie' => anubis }
    ]
    expected = {
      200 => :inconclusive, 202 => :inconclusive, 403 => :inconclusive,
      405 => :inconclusive, 503 => :inconclusive, 404 => :fail, 410 => :fail
    }
    challenges.product(expected.to_a).each_with_index do |(headers, (code, result)), i|
      url = "https://www.example.org/challenge-#{i}"
      stub_request(:get, url).to_return(status: code, headers: headers)
      assert_equal result, LinkChecker.new(retries: 0).url_status(url), "#{headers} #{code}"
    end
    url = 'https://www.example.org/ordinary-cookie'
    stub_request(:get, url).to_return(status: 200, headers: { 'Set-Cookie' => 'a=b' })
    assert_equal :ok, LinkChecker.new.url_status(url)
  end

  test 'timeouts fail unless the caller asks to tell them apart' do
    url = 'https://www.example.org/slow'
    [Net::OpenTimeout, Net::ReadTimeout, Errno::ETIMEDOUT].each do |error|
      stub_request(:get, url).to_raise(error)
      assert_equal :fail, LinkChecker.new(retries: 0).url_status(url)
      checker = LinkChecker.new(retries: 0, timeout_result: :timeout)
      assert_equal :timeout, checker.url_status(url)
      assert_empty checker.cache
    end
    # Other ways to get no answer aren't timeouts
    stub_request(:get, url).to_raise(Errno::ECONNREFUSED)
    assert_equal :fail, LinkChecker.new(retries: 0, timeout_result: :timeout).url_status(url)
  end

  test 'after a host times out, its other links get only one try' do
    dead = %w[a b].map { |page| "https://dead.example.org/#{page}" }
    stubs = dead.map { |url| stub_request(:get, url).to_timeout }
    error_url = 'https://busy.example.org/'
    error_stub = stub_request(:get, error_url).to_return(status: 500)

    checker = LinkChecker.new(resolver: ->(_host) { [IPAddr.new('1.1.1.1')] })
    dead.each { |url| assert_equal :fail, checker.url_status(url) }
    assert_requested stubs.first, times: LinkChecker::DEFAULT_RETRIES + 1
    assert_requested stubs.last, times: 1
    checker.url_status(error_url)
    assert_requested error_stub, times: LinkChecker::DEFAULT_RETRIES + 1
  end

  test 'a dead site leaves time to check a project\'s other links' do
    one_dead_site = (LinkChecker::DEFAULT_RETRIES + 1) * LinkChecker::DEFAULT_TIMEOUT
    assert_operator Project::LINK_CHECK_MAX_DURATION, :>=, 2 * one_dead_site
  end

  test 'failing to connect is inconclusive if it may be our network' do
    url = 'https://public.example.org/ipv6'
    ipv6_only = ->(_host) { [IPAddr.new('2606:4700::6812:19ef')] }
    [Errno::ENETUNREACH, Net::OpenTimeout].each do |error|
      stub_request(:get, url).to_raise(error)
      assert_equal :inconclusive, LinkChecker.new(retries: 0, resolver: ipv6_only).url_status(url)
    end
    # Where IPv6 works, IPv6-only sites are checked normally
    stub_request(:get, url).to_return({ status: 200 }, { status: 404 })
    assert_equal :ok, LinkChecker.new(resolver: ipv6_only).url_status(url)
    assert_equal :fail, LinkChecker.new(resolver: ipv6_only).url_status(url)

    broken_dns = ->(_host) { raise Errno::EPERM, 'getifaddrs' }
    assert_equal :inconclusive, LinkChecker.new(retries: 0, resolver: broken_dns).url_status(url)
  end

  test 'after a 429, the run sends that host nothing more' do
    stopped = {}
    stub_request(:get, 'https://www.example.org/a').to_return(status: 429)
    later = stub_request(:get, 'https://www.example.org/b')
    other = stub_request(:get, 'https://public.example.org/c').to_return(status: 200)
    assert_equal :inconclusive, LinkChecker.new(stopped_hosts: stopped).url_status('https://www.example.org/a')
    # A fresh checker in the same run shares stopped_hosts.
    checker = LinkChecker.new(stopped_hosts: stopped)
    assert_equal :inconclusive, checker.url_status('https://www.example.org/b')
    assert_equal :ok, checker.url_status('https://public.example.org/c')
    assert_not_requested later
    assert_requested other
    assert_equal({ 'www.example.org' => 1 }, stopped)
  end

  test 'skip_dead_sites skips the other links of a site we cannot connect to' do
    { Net::OpenTimeout => :timeout, Errno::ECONNREFUSED => :fail, OpenSSL::SSL::SSLError => :fail }
      .each do |error, result|
      WebMock.reset!
      Rails.cache.delete(LinkChecker.dead_site_cache_key(URI('https://dead.example.org/')))
      dead = stub_request(:get, %r{\Ahttps://dead\.example\.org/}).to_raise(error)
      stub_request(:get, 'https://www.example.org/moved')
        .to_return(status: 302, headers: { 'Location' => 'https://dead.example.org/c' })
      stub_request(:get, 'http://dead.example.org/a').to_return(status: 200)
      options = { retries: 0, timeout_result: :timeout, resolver: ->(_host) { [IPAddr.new('93.184.216.34')] } }
      checker = LinkChecker.new(skip_dead_sites: true, **options)
      urls = %w[https://dead.example.org/a https://dead.example.org/b https://www.example.org/moved]
      assert_equal([result] * 3, urls.map { |url| checker.url_status(url) })
      assert_requested dead, times: 1
      assert_equal :ok, checker.url_status('http://dead.example.org/a')

      # Other checkers skip it too, until we're due to try again.
      checker = LinkChecker.new(skip_dead_sites: true, **options)
      assert_equal result, checker.url_status(urls.first)
      assert_requested dead, times: 1
      travel(LinkChecker::DEAD_SITE_CACHE_TTL + 1) { checker.url_status(urls.second) }
      assert_requested dead, times: 2

      # Without it (e.g., in the batch), we try them all.
      checker = LinkChecker.new(**options)
      assert_equal([result] * 3, urls.map { |url| checker.url_status(url) })
      assert_requested dead, times: 5
    end
  end

  test 'with skip_dead_sites, a 429 stops later requests to that site for a while' do
    key = LinkChecker.dead_site_cache_key(URI('https://busy.example.org/'))
    stub_link_check_dns('busy.example.org')
    busy = stub_request(:get, %r{\Ahttps://busy\.example\.org/}).to_return(status: 429)
    LinkChecker.new.url_status('https://busy.example.org/a')
    assert_not Rails.cache.exist?(key) # The batch keeps this to itself
    2.times do |i|
      checker = LinkChecker.new(skip_dead_sites: true)
      assert_equal :inconclusive, checker.url_status("https://busy.example.org/#{i}")
    end
    assert_requested busy, times: 2
  end

  test 'slow DNS cannot exceed the time limits' do
    slow_dns = ->(_host) { sleep(5) }
    [{ timeout: 0.1 }, { timeout: 3, max_total_duration: 0.1 }].each do |limits|
      checker = LinkChecker.new(retries: 0, resolver: slow_dns, **limits)
      start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_equal :inconclusive, checker.url_status('https://www.example.org/slow-dns')
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - start, :<, 2
    end
  end

  test 'a slow or missing page does not make its site dead' do
    checker = LinkChecker.new(retries: 0, timeout_result: :timeout, skip_dead_sites: true)
    slow = 'https://www.example.org/slow'
    stub_request(:get, slow).to_raise(Net::ReadTimeout)
    assert_equal :timeout, checker.url_status(slow)
    [404, 500].each do |code|
      url = "https://www.example.org/#{code}"
      stub_request(:get, url).to_return(status: code)
      checker.url_status(url)
    end
    assert_nil Rails.cache.read(LinkChecker.dead_site_cache_key(URI(slow)))
  end

  test 'with skip_dead_sites, addresses share the time to connect' do
    uri = URI('https://www.example.org/')
    addresses = %w[93.184.216.34 93.184.216.35].map { |ip| IPAddr.new(ip) }
    { false => 3, true => 1.0 }.each do |skip, seconds|
      checker = LinkChecker.new(skip_dead_sites: skip, resolver: ->(_host) { addresses })
      assert_equal seconds, checker.send(:connect_timeout, uri, 3)
    end
  end

  test 'loading a cached status does not make it last longer' do
    url = 'https://example.org/expires'
    LinkChecker.shared_status_cache([])[url] = :ok
    travel(LinkChecker::URL_STATUS_CACHE_TTL - 60) do
      assert_equal :ok, LinkChecker.shared_status_cache([url])[url]
    end
    travel(LinkChecker::URL_STATUS_CACHE_TTL + 60) do
      assert_empty LinkChecker.shared_status_cache([url])
    end
  end

  test 'shared_status_cache seeds from Rails.cache and shares only successes' do
    cached_url = 'https://www.example.org/cached-status'
    uncached_url = 'https://www.example.org/uncached-status'
    Rails.cache.write(LinkChecker.status_cache_key(cached_url), :ok)

    cache = LinkChecker.shared_status_cache([cached_url, uncached_url])
    assert_equal :ok, cache[cached_url]
    assert_nil cache[uncached_url]

    # A seeded status avoids a network request entirely.
    checker = LinkChecker.new(cache: cache)
    assert_equal :ok, checker.url_status(cached_url)
    assert_not_requested :get, cached_url

    # Later requests see a success, but not a failure (it may get fixed).
    cache[uncached_url] = :fail
    assert_equal :fail, cache[uncached_url]
    assert_empty LinkChecker.shared_status_cache([uncached_url])
    cache[uncached_url] = :ok
    assert_equal :ok, LinkChecker.shared_status_cache([uncached_url])[uncached_url]

    # An inconclusive result isn't cached at all.
    blocked_url = 'https://www.example.org/inconclusive'
    stub_request(:get, blocked_url).to_return(status: 403)
    assert_equal :inconclusive, checker.url_status(blocked_url)
    assert_not cache.key?(blocked_url)
  end

  test 'status_cache_key is stable and URL-safe' do
    key = LinkChecker.status_cache_key('https://www.example.org/ünïcode?q=1#frag')
    assert_equal key, LinkChecker.status_cache_key('https://www.example.org/ünïcode?q=1#frag')
    assert_not_equal key, LinkChecker.status_cache_key('https://www.example.org/other')
    assert_match(%r{\Alink-checker/status/[0-9a-f]{64}\z}, key)
  end

  test 'url_status returns true for 200 OK and caches result' do
    url = 'https://www.example.org/working'
    stub = stub_request(:get, url).to_return(status: 200, body: 'ok')

    checker = LinkChecker.new
    assert_equal :ok, checker.url_status(url)
    assert_equal :ok, checker.url_status(url)
    assert_requested stub, times: 1
  end

  # Use a real connection: Net::HTTP itself is what reads bodies, and
  # WebMock replaces it. The server never sends the body it promises, so
  # trying to read it times out, and that isn't :ok.
  test 'url_status does not read response bodies' do
    server = TCPServer.new('127.0.0.1', 0)
    client = TCPSocket.new('127.0.0.1', server.addr[1])
    connection = server.accept
    connection.write("HTTP/1.1 200 OK\r\nContent-Length: 1000000\r\n\r\n")
    WebMock.disable!

    TCPSocket.stub(:open, client) do
      checker = LinkChecker.new(retries: 0, timeout: 1)
      assert_equal :ok, checker.url_status('http://www.example.org/large')
    end
    assert_predicate client, :closed?
  ensure
    WebMock.enable!
    [connection, client, server].compact.each(&:close)
  end

  test 'url_status follows redirects including relative Location headers' do
    start_url = 'https://www.example.org/old-doc'
    dest_url = 'https://www.example.org/new-doc'
    stub_request(:get, start_url)
      .to_return(status: 301, headers: { 'Location' => '/new-doc' })
    stub_request(:get, dest_url)
      .to_return(status: 200, body: 'moved content')

    checker = LinkChecker.new
    assert_equal :ok, checker.url_status(start_url)
  end

  test 'url_status follows redirects that need percent-encoding' do
    {
      "/caf\u00e9" => '/caf%C3%A9', "/caf\xE9".b => '/caf%E9', '/a b' => '/a%20b',
      '/a|b' => '/a%7Cb', '/{a}' => '/%7Ba%7D', '/a%20b?c=%2f' => '/a%20b?c=%2f'
    }.each do |location, path|
      url = 'https://www.example.org/start'
      SsrfFilter.stub(:get, redirect_then_ok(url, location, path)) do
        assert_equal :ok, LinkChecker.new.url_status(url), location.inspect
      end
    end
  end

  # WebMock treats equivalent URLs alike, so use a fake SsrfFilter.get to see
  # exactly what we request.
  def redirect_then_ok(start, location, path)
    lambda do |url, **_options, &block|
      if url == start
        response = Net::HTTPFound.new('1.1', '302', 'Found')
        response['Location'] = location
      else
        assert_equal "https://www.example.org#{path}", url
        response = Net::HTTPOK.new('1.1', '200', 'OK')
      end
      block.call(response)
    end
  end

  # @return [Hash] WebMock options matching only the browser-like retry
  def browser_like
    { headers: LinkChecker::BROWSER_LIKE_HEADERS.slice('User-Agent') }
  end

  test 'a 404 is asked again once, as a browser-like agent, and then fails' do
    url = 'https://www.example.org/missing'
    stub_request(:get, url).to_return(status: 404, body: 'not found')

    assert_equal :fail, LinkChecker.new(retries: 2).url_status(url)
    assert_requested :get, url, times: 2
    assert_requested :get, url, times: 1, **browser_like
  end

  test 'after a 404 or 410, only getting the page changes the conclusion' do
    # Like git.libreoffice.org: a redirect to a page that dislikes our agent
    url = 'https://www.example.org/picky'
    page = 'https://git.example.org/picky'
    stub_request(:get, url).to_return(status: 301, headers: { 'Location' => page })
    stub_request(:get, page).to_return(status: 410)
    retried = stub_request(:get, page).with(**browser_like).to_return(status: 200)
    assert_equal :ok, LinkChecker.new.url_status(url)

    challenge = { status: 200, headers: { 'cf-mitigated' => 'challenge' } }
    [challenge, { status: 403 }, { status: 500 }].each do |response|
      retried.to_return(**response)
      assert_equal :fail, LinkChecker.new.url_status(url), response
    end
    retried.to_timeout
    assert_equal :fail, LinkChecker.new.url_status(url)
  end

  test 'a 404 with no time left to ask again is inconclusive' do
    url = 'https://www.example.org/late'
    stub = stub_request(:get, url).to_return(status: 404)
    checker = LinkChecker.new
    out_of_time = [false, true]
    checker.stub(:deadline_exceeded?, -> { out_of_time.shift }) do
      assert_equal :inconclusive, checker.url_status(url)
    end
    assert_requested stub, times: 1
  end

  test 'requests ask for HTML without looking like a browser at first' do
    url = 'https://www.example.org/html'
    stub_request(:get, url).to_return(status: 200)
    assert_equal :ok, LinkChecker.new.url_status(url)
    assert_requested(:get, url) do |request|
      request.headers['Accept'].start_with?('text/html') &&
        request.headers['User-Agent'].exclude?('Mozilla')
    end
  end

  test 'pages only maintainers can see are inconclusive, unrequested' do
    repo = 'https://github.com/ossf/scorecard'
    stub_request(:get, /./).to_return(status: 404)
    %w[
      /security/code-scanning /security/code-scanning?query=is%3Aopen
      /security/secret-scanning /security/dependabot/3 /security/quality
      /network/alerts /settings /settings/branches
    ].each { |path| assert_equal :inconclusive, LinkChecker.new.url_status(repo + path), path }
    %w[/security/dashboard /security/vulnerability_report /dependencies /settings/ci_cd].each do |path|
      url = "https://gitlab.example.org/group/sub/project/-#{path}"
      assert_equal :inconclusive, LinkChecker.new.url_status(url), path
    end
    assert_not_requested :get, /./
    %w[/security /security/advisories /network/dependencies /blob/main/settings /settings-guide]
      .each { |path| assert_equal :fail, LinkChecker.new.url_status(repo + path), path }
  end

  test 'url_status retries on transient 500 error and succeeds if recovered' do
    url = 'https://www.example.org/flaky'
    stub = stub_request(:get, url)
           .to_return(status: 503)
           .then.to_return(status: 200, body: 'recovered')

    checker = LinkChecker.new(retries: 2)
    assert_equal :ok, checker.url_status(url)
    assert_requested stub, times: 2
  end

  test 'a server error is inconclusive even if other tries get no answer' do
    url = 'https://www.example.org/overloaded'
    [
      [{ status: 500 }, { timeout: true }, { timeout: true }],
      [{ timeout: true }, { status: 500 }, { timeout: true }]
    ].each do |tries|
      stub = stub_request(:get, url)
      tries.each { |try| try[:timeout] ? stub.to_timeout : stub.to_return(try) }
      assert_equal :inconclusive, LinkChecker.new(retries: 2).url_status(url)
    end
    # But the page not being there is still a failure
    stub_request(:get, url).to_return(status: 500).then.to_return(status: 404)
    assert_equal :fail, LinkChecker.new(retries: 2).url_status(url)
  end

  test 'server errors that persist past retries are inconclusive' do
    url = 'https://www.example.org/down'
    stub = stub_request(:get, url).to_return(status: 502)

    checker = LinkChecker.new(retries: 1)
    assert_equal :inconclusive, checker.url_status(url)
    assert_requested stub, times: 2
  end

  test 'local URLs are inconclusive, and credentials fail, without a request' do
    checker = LinkChecker.new
    assert_equal :fail, checker.url_status('https://user:pass@example.org/secret')
    assert_equal :inconclusive, checker.url_status('http://localhost/admin')
    assert_equal :inconclusive, checker.url_status('http://127.0.0.1/admin')
    assert_equal :inconclusive, checker.url_status('http://169.254.169.254/latest/meta-data/')
    assert_equal :inconclusive, checker.url_status('http://192.168.1.1/status')
    assert_equal :inconclusive, checker.url_status('http://[::1]/status')
  end

  test 'DNS names resolving to private addresses are rejected without a request' do
    url = 'https://private.example.org/secret'
    checker = LinkChecker.new(resolver: ->(_host) { [IPAddr.new('127.0.0.1')] })
    assert_equal :fail, checker.url_status(url)
    assert_not_requested :get, url
  end

  test 'redirects into private DNS addresses are rejected without fetching the target' do
    url = 'https://public.example.org/start'
    target = 'https://private.example.org/secret'
    resolver = ->(host) { [IPAddr.new(host.start_with?('private') ? '10.0.0.1' : '1.1.1.1')] }
    stub_request(:get, url).to_return(status: 302, headers: { 'Location' => target })
    checker = LinkChecker.new(resolver: resolver)
    assert_equal :fail, checker.url_status(url)
    assert_requested :get, url
    assert_not_requested :get, target
  end

  test 'redirect loops are inconclusive; malformed redirect locations fail' do
    url = 'https://public.example.org/loop'
    stub = stub_request(:get, url).to_return(status: 302, headers: { 'Location' => url })
    checker = LinkChecker.new(redirect_limit: 2, resolver: ->(_host) { [IPAddr.new('1.1.1.1')] })
    assert_equal :inconclusive, checker.url_status(url)
    assert_requested stub, times: 2

    bad_redirect_url = 'https://public.example.org/bad-redirect'
    stub_request(:get, bad_redirect_url)
      .to_return(status: 302, headers: { 'Location' => 'http://[::1]:badport' })
    assert_equal :fail, checker.url_status(bad_redirect_url)
  end

  test 'network errors and test-harness blocks are handled' do
    resolver = ->(_host) { [IPAddr.new('1.1.1.1')] }
    checker = LinkChecker.new(retries: 0, resolver: resolver)

    err_url = 'https://public.example.org/socket-error'
    stub_request(:get, err_url).to_raise(SocketError.new('connection reset'))
    assert_equal :fail, checker.url_status(err_url)

    blocked_url = 'https://public.example.org/unstubbed'
    assert_equal :inconclusive, checker.url_status(blocked_url)

    # Verify fatal exceptions still propagate outside the retry handler.
    # rubocop:disable-next Lint/InheritException
    fatal_exception = Class.new(Exception)
    fatal_url = 'https://public.example.org/fatal-error'
    stub_request(:get, fatal_url).to_raise(fatal_exception)
    assert_raises(fatal_exception) { checker.url_status(fatal_url) }
  end

  test 'WebMock blocks are inconclusive when VCR is disabled' do
    VCR.turned_off do
      checker = LinkChecker.new
      assert_equal :inconclusive, checker.url_status('https://public.example.org/blocked')
    end
  end

  test 'max_total_duration bounds link checks and stops when deadline is exceeded' do
    url = 'https://www.example.org/bounded'
    stub = stub_request(:get, url).to_return(status: 200, body: 'ok')

    active_checker = LinkChecker.new(max_total_duration: 5)
    assert_equal :ok, active_checker.url_status(url)
    assert_requested stub, times: 1

    expired_checker = LinkChecker.new(max_total_duration: -1)
    skipped_url = 'https://www.example.org/never-called'
    assert_equal :inconclusive, expired_checker.url_status(skipped_url)
    assert_not_requested :get, skipped_url
    assert_in_delta 0.001, expired_checker.send(:request_timeout_budget), 0.0001
  end
end
