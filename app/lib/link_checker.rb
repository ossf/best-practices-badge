# frozen_string_literal: true

# Copyright 2015-2026, the Linux Foundation, and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'addressable/uri'
require 'digest'
require 'ipaddr'
require 'net/http'
require 'timeout'
require 'uri'
require 'ssrf_filter'

# Check URLs in project fields and criteria justifications to determine if
# they are reachable, with retry support for transient failures.
# Each check gives :ok, :fail, or :inconclusive; see
# docs/broken_link_checking_plan.md, "Classifying a single check".
# rubocop:disable-next Metrics/ClassLength
class LinkChecker
  # Text without a match can't have an http(s) link when rendered. Our
  # markdown processors also turn "www.example.org" into a link.
  POSSIBLE_LINK = %r{https?://|www\.}i

  # Visual cue for the automated broken-link markers: LINK + COLLISION.
  # Two single-code-point emoji-presentation glyphs, chosen for wide font and
  # screen-reader support. English words accompany it for accessibility.
  BROKEN_LINK_EMOJI = '🔗💥'

  # The broken-link marker we put in a justification when a URL in it
  # becomes Final; one per URL. At the start, it means that the justification
  # no longer counts; at the end, that it still does. See
  # docs/broken_link_checking_plan.md, "The broken-link marker".
  # Captures: [1]=url, [2]=date first found failing.
  BROKEN_LINK_MARKER =
    %r{// #{BROKEN_LINK_EMOJI} Broken link \(FAILED\): <(https?://[^>]+)>, detected (\d{4}-\d{2}-\d{2})\.\s*}

  # A justification that no longer counts. Mirrored in project-form.js.
  BROKEN_LINK_PREFIX_REGEX = /\A#{BROKEN_LINK_MARKER}/

  # The only responses that say the page isn't there (we believe them even if
  # the site uses bot challenges). Every other error response means "couldn't
  # tell" (:inconclusive), because we must not take away a badge merely
  # because a site wouldn't answer *us*. Bot blockers use many codes (e.g.,
  # Anubis lets each site choose), so we don't list them.
  NOT_THERE_CODES = [404, 410].freeze

  # Headers and a cookie that show we got a bot challenge instead of the
  # page. We need these because a challenge can look like a success: by
  # default Anubis sends 200, and AWS sends 202.
  CHALLENGE_HEADERS = %w[cf-mitigated x-amzn-waf-action].freeze # Cloudflare, AWS
  CHALLENGE_COOKIE = /anubis-cookie-verification/

  # Problems worth retrying => our conclusion if they persist.
  # A dead site often just times out or refuses connections, so those are
  # failures; the batch acts only if that continues for weeks.
  RETRYABLE = { server_error: :inconclusive, no_answer: :fail, timeout: :fail }.freeze

  # Characters not permitted in a valid URI string.
  INVALID_URI_CHARS = %r{[^-A-Za-z0-9_.~!*'\(\);:@&=+$,/?#\[\]%]}

  TIMEOUT_ERRORS = [Timeout::Error, Errno::ETIMEDOUT].freeze # Includes Net::*Timeout

  # Errors that show we couldn't connect to a site at all, unlike, e.g., a
  # page that's slow to answer.
  CONNECT_ERRORS = [
    Net::OpenTimeout, OpenSSL::SSL::SSLError,
    Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ENETUNREACH
  ].freeze

  # How long to skip a site that we couldn't connect to, or that said we sent
  # too many requests. It's short because the site may come back.
  DEAD_SITE_CACHE_TTL = 5.minutes

  # Seconds to try to connect, if we're skipping dead sites. It must be less
  # than the time limit for the whole request, or we couldn't tell a site
  # that we can't connect to from a slow page.
  CONNECT_TIMEOUT = 2.0

  DEFAULT_REDIRECT_LIMIT = 10
  DEFAULT_RETRIES = 2
  DEFAULT_TIMEOUT = 10

  # Don't add "Mozilla" here: by default, Anubis challenges any user agent
  # with that in it, so we'd learn less about the many sites that use Anubis.
  USER_AGENT = 'OpenSSF-Best-Practices-Badge-LinkChecker/1.0'

  # We must ask for HTML: GitLab answers 404 for a project's issue list if
  # we accept just anything (Net::HTTP's default).
  HEADERS = {
    'User-Agent' => USER_AGENT,
    'Accept' => 'text/html,application/xhtml+xml,*/*;q=0.8'
  }.freeze

  # Why we need a second user agent: some servers claim a page isn't there
  # if the user agent doesn't look like a browser's. The case that made this
  # necessary, seen 2026-12-29, is LibreOffice's repository,
  # https://gerrit.libreoffice.org/gitweb?p=core.git, which redirects to
  # https://git.libreoffice.org/?p=core.git. With USER_AGENT that gives 410
  # ("gone"), but with this one it gives 200 and the page.
  # So we don't believe a 404 or 410 until we've asked again this way, which
  # still says who we are. We can't use only this one, because Anubis
  # challenges it (see USER_AGENT).
  BROWSER_LIKE_HEADERS =
    HEADERS.merge('User-Agent' => "Mozilla/5.0 (compatible; #{USER_AGENT})").freeze

  # Pages where we know that even a 404 wouldn't tell us anything, so we
  # don't request them. To add a case, add a pattern that matches its
  # normalized URLs, and say why.
  KNOWN_INCONCLUSIVE_URLS = Regexp.union(
    # GitHub pages that only a project's maintainers can see. GitHub answers
    # 404 to everyone else, so we can't tell if they're there.
    %r{
      \Ahttps?://(?:www\.)?github\.com/[^/?]+/[^/?]+/
      (?:security/(?:code-scanning|secret-scanning|dependabot|quality)|
         network/alerts|settings)(?:[/?]|\z)
    }x,
    # The same for GitLab, on any host ("/-/" is specific to GitLab).
    %r{
      \Ahttps?://[^/?]+/[^?]+/-/
      (?:security/(?:configuration|dashboard|discover|vulnerability_report)|
         audit_events|dependencies|settings)(?:[/?]|\z)
    }x
  )

  # SsrfFilter options that are the same for every request. We follow
  # redirects ourselves, so that each hop is checked.
  REQUEST_OPTIONS = {
    scheme_whitelist: %w[http https].freeze,
    max_redirects: 0,
    allow_unfollowed_redirects: true
  }.freeze

  # Seconds a working URL stays in the shared cross-request cache.
  # It's long enough that someone editing for a while rarely waits for the same
  # link twice. The cached status only saves time; the background batch
  # still does the thorough periodic pass.
  URL_STATUS_CACHE_TTL = (ENV['BADGEAPP_LINK_STATUS_CACHE_TTL'] || (2 * 60 * 60)).to_i

  # Results we cache during a run; we never cache a "couldn't tell" result.
  CACHEABLE_STATUSES = %i[ok fail].freeze

  # Hash of url => :ok/:fail that also records each :ok in Rails.cache, so a
  # user saving repeatedly doesn't wait for the same working URLs each time.
  # We don't record failures there: the user may fix the page and save again.
  # Only the check after a save uses this; the batch must not (its
  # evidence must come from its own, more thorough checks).
  class SharedStatusCache < Hash
    def []=(url, status)
      super
      return unless status == :ok

      Rails.cache.write(
        LinkChecker.status_cache_key(url), status,
        expires_in: LinkChecker::URL_STATUS_CACHE_TTL
      )
    end
  end

  PRIVATE_IP_RANGES = [
    IPAddr.new('0.0.0.0/8'),
    IPAddr.new('10.0.0.0/8'),
    IPAddr.new('100.64.0.0/10'),
    IPAddr.new('127.0.0.0/8'),
    IPAddr.new('169.254.0.0/16'),
    IPAddr.new('172.16.0.0/12'),
    IPAddr.new('192.168.0.0/16'),
    IPAddr.new('::1/128'),
    IPAddr.new('fc00::/7'),
    IPAddr.new('fe80::/10')
  ].freeze

  class << self
    # Cache key for one URL's status. Hashed so long or unusual URLs still
    # produce safe, fixed-length cache keys.
    def status_cache_key(url)
      "link-checker/status/#{Digest::SHA256.hexdigest(url)}"
    end

    # Cache key for a site we couldn't connect to. It includes the scheme and
    # port because, e.g., a site with a broken certificate may still work
    # with "http".
    # @param uri [URI::HTTP] any URL on that site
    def dead_site_cache_key(uri)
      "link-checker/dead-site/#{uri.scheme}://#{uri.host}:#{uri.port}"
    end

    # Build a status cache pre-seeded from Rails.cache for the given URLs.
    # @param urls [Array<String>] URLs whose cached statuses to load
    # @return [SharedStatusCache] cache of url => :ok/:fail statuses
    def shared_status_cache(urls)
      cache = SharedStatusCache.new
      urls.each do |url|
        status = Rails.cache.read(status_cache_key(url))
        # Use "store", not "[]=", because "[]=" would write it to Rails.cache
        # again, so it wouldn't expire while someone keeps saving.
        cache.store(url, status) if status
      end
      cache
    end

    # The links readers see in a justification, except any a broken-link
    # marker in it covers (we've already acted on those; see the plan's
    # "Markers stop repeats"). There are none if it's a comment ("// ...").
    # @param text [String, nil] justification text
    # @return [Hash{String=>String}] normalized URL => URL as linked
    def urls_in_justification(text)
      return {} if strip_broken_link_markers(text).start_with?('// ')

      rendered_links(text).index_by { |url| normalize_url(url) }
                          .except(nil, *marker_urls(text))
    end

    # @return [Array<String>] normalized URLs named by broken-link markers
    def marker_urls(text)
      text.to_s.scan(BROKEN_LINK_MARKER).filter_map { |url, _date| normalize_url(url) }
    end

    # Remove all broken-link markers.
    def strip_broken_link_markers(text)
      text.to_s.gsub(BROKEN_LINK_MARKER, '').strip
    end

    # Put a broken-link marker at the start of a justification, keeping
    # its text (and any earlier markers).
    # @param text [String] justification text
    # @param broken_url [String] the URL, as the owner wrote it
    # @param date_str [String] ISO date the URL was first found failing
    # @return [String] text with the marker prefixed
    def format_broken_prefix(text, broken_url, date_str)
      "#{format_broken_marker(broken_url, date_str)} #{text.to_s.strip}".strip
    end

    # Like format_broken_prefix, but put the marker at the end, so readers
    # know the link broke but the justification still counts.
    def format_broken_suffix(text, broken_url, date_str)
      "#{text.to_s.strip}\n\n#{format_broken_marker(broken_url, date_str)}"
    end

    # Normalize a URL so equivalent spellings share one check and one
    # pending_findings entry: remove the fragment (never sent to the server),
    # convert a non-ASCII host name with IDNA, and percent-encode other
    # non-ASCII characters (our URL checks accept only ASCII).
    # @param url [String, nil]
    # @return [String, nil] the normalized URL, nil if it doesn't parse
    def normalize_url(url)
      uri = Addressable::URI.parse(url.to_s)
      return if %w[http https].exclude?(uri.scheme&.downcase) || uri.host.blank?

      uri.fragment = nil
      uri.normalize.to_s
    rescue Addressable::URI::InvalidURIError, ArgumentError, TypeError
      nil
    end

    # The http(s) links in the text when it's rendered. We render it just as
    # its page does, so we check exactly the links readers see. A URL that
    # isn't a link (e.g., in backticks, or an image's source) isn't included.
    # The regex is safe because our markdown processors escape or remove raw
    # HTML, so they create every "<a" here.
    # @param text [String, nil]
    # @return [Array<String>] the links' URLs, in order
    def rendered_links(text)
      return [] unless text&.match?(POSSIBLE_LINK) # Skip slow rendering

      MarkdownProcessor.render(text).scan(%r{<a href="(https?://[^"]*)"}i)
                       .map { |(url)| CGI.unescapeHTML(url) }
    end

    private

    def format_broken_marker(broken_url, date_str)
      "// #{BROKEN_LINK_EMOJI} Broken link (FAILED): <#{broken_url}>, detected #{date_str}."
    end
  end

  # rubocop:disable-next Metrics/ParameterLists
  def initialize(
    retries: DEFAULT_RETRIES,
    timeout: DEFAULT_TIMEOUT,
    redirect_limit: DEFAULT_REDIRECT_LIMIT,
    max_total_duration: nil,
    cache: {},
    resolver: CachedDnsResolver,
    stopped_hosts: {},
    skip_dead_sites: false,
    timeout_result: RETRYABLE[:timeout]
  )
    @retries = retries
    @timeout = timeout
    @redirect_limit = redirect_limit
    @max_total_duration = max_total_duration
    @deadline = nil
    @cache = cache
    # Hosts that didn't answer in time, even after retrying
    @timed_out_hosts = Set.new
    @resolver = resolver
    # Host => URLs skipped. Once a host answers 429 ("too many requests"),
    # we send it nothing more this run. Share it across one run's checkers.
    @stopped_hosts = stopped_hosts
    # If true, once we can't connect to a site (or it answers 429), give its
    # other links the same result without trying. Rails.cache has an entry
    # for each such site.
    # The batch must not use this, because it needs evidence about each link.
    @skip_dead_sites = skip_dead_sites
    # What url_status returns if the site never answers in time. A caller
    # making only one quick try can ask for :timeout to tell them apart.
    @conclusions = RETRYABLE.merge(timeout: timeout_result)
  end

  attr_reader :cache

  # @param url [String] the URL to check (we check its normalized form)
  # @return [Symbol] :ok, :fail, :inconclusive, or timeout_result
  def url_status(url)
    url = self.class.normalize_url(url)
    return :inconclusive unless url
    return @cache[url] if @cache.key?(url)

    status = check_with_retries(url)
    @cache[url] = status if CACHEABLE_STATUSES.include?(status)
    status
  end

  private

  # rubocop:disable-next Metrics/MethodLength
  def check_with_retries(url)
    unless valid_http_url?(url)
      # A local URL is normally an instruction (e.g., "start it, then open
      # http://localhost:3000"), not evidence, so it isn't a broken link.
      return local_url?(url) ? :inconclusive : :fail
    end

    host = URI.parse(url).host
    if @stopped_hosts.key?(host)
      @stopped_hosts[host] += 1
      return :inconclusive
    end
    statuses = []
    tries_for(host).times do
      statuses << (status = perform_request(url, @redirect_limit, HEADERS))
      return confirm_not_there(url) if status == :not_there
      return status unless @conclusions.key?(status)
    end
    @timed_out_hosts.add(host) if statuses.all?(:timeout)
    # A server error shows that the site exists, even if it didn't answer
    # another try (e.g., because it's overloaded).
    @conclusions[statuses.include?(:server_error) ? :server_error : statuses.last]
  end

  # Try only once if this host has already timed out. One dead site mustn't
  # use up the time that we need to check the other links.
  # @return [Integer]
  def tries_for(host)
    @timed_out_hosts.include?(host) ? 1 : @retries.succ
  end

  # Ask again as BROWSER_LIKE_HEADERS explains. Only getting the page
  # changes our conclusion; e.g., a bot challenge doesn't, because the first
  # answer still says that the page isn't there.
  def confirm_not_there(url)
    return :inconclusive if deadline_exceeded?

    perform_request(url, @redirect_limit, BROWSER_LIKE_HEADERS) == :ok ? :ok : :fail
  end

  # @param url [String] a normalized URL (so Addressable can parse it)
  def local_url?(url)
    private_or_local_host?(Addressable::URI.parse(url).host)
  end

  def valid_http_url?(url)
    return false unless url.start_with?('https://', 'http://')
    return false if INVALID_URI_CHARS.match?(url)

    uri = URI.parse(url)
    return false unless uri.is_a?(URI::HTTP) || uri.is_a?(URI::HTTPS)
    return false if uri.host.blank? || uri.user.present? || uri.password.present?

    !private_or_local_host?(uri.host)
  rescue URI::InvalidURIError
    false
  end

  def private_or_local_host?(host)
    normalized = host.downcase(:ascii).delete_prefix('[').delete_suffix(']')
    return true if normalized == 'localhost' || normalized.end_with?('.localhost', '.local')

    ip = IPAddr.new(normalized)
    PRIVATE_IP_RANGES.any? { |range| range.include?(ip) }
  rescue IPAddr::InvalidAddressError
    false
  end

  # @return [Symbol] :ok, :fail, :inconclusive, :not_there, or a key of
  #   RETRYABLE
  # rubocop:disable-next Metrics/MethodLength, Metrics/AbcSize
  def perform_request(url, limit, headers)
    return :inconclusive if deadline_exceeded?
    # Some sites redirect endlessly if you don't keep cookies, as we don't
    return :inconclusive if limit <= 0

    uri = URI.parse(url)
    return :fail unless valid_http_url?(url)
    return :inconclusive if KNOWN_INCONCLUSIVE_URLS.match?(url)

    dead_site_status = Rails.cache.read(self.class.dead_site_cache_key(uri)) if @skip_dead_sites
    return dead_site_status if dead_site_status

    response = http_link_check(uri, headers)
    classify_response(uri, response, limit, headers)
  rescue SsrfFilter::Error
    :fail
  rescue *webmock_blocked_request_errors
    :inconclusive
  rescue StandardError => e
    return :inconclusive if test_harness_blocked?(e) || deadline_exceeded?

    status = no_response_status(uri, e)
    note_dead_site(uri, status) if @skip_dead_sites && CONNECT_ERRORS.any? { |error| e.is_a?(error) }
    status
  end

  # @return [Symbol] what it means that a request raised this error
  def no_response_status(uri, error)
    return :inconclusive if maybe_our_network?(uri.hostname)

    TIMEOUT_ERRORS.any? { |type| error.is_a?(type) } ? :timeout : :no_answer
  end

  # @param status [Symbol] the result for every link to this site
  def note_dead_site(uri, status)
    Rails.cache.write(self.class.dead_site_cache_key(uri), status, expires_in: DEAD_SITE_CACHE_TTL)
  end

  # Stop asking this host for the rest of the run and, if we're sharing what
  # we learn about sites, for DEAD_SITE_CACHE_TTL.
  def note_too_many_requests(uri)
    @stopped_hosts[uri.host] ||= 0
    note_dead_site(uri, :inconclusive) if @skip_dead_sites
  end

  # Could a failure to connect be our network's fault instead of the site's?
  # It could if the site has only IPv6 addresses, since our network may not
  # support IPv6 (Heroku's Cedar generation doesn't), or if DNS itself broke
  # or is too slow.
  def maybe_our_network?(hostname)
    Timeout.timeout(request_timeout_budget) { @resolver.call(hostname) }.none?(&:ipv4?)
  rescue StandardError
    true
  end

  # Request the URL to learn its status, without fetching its body.
  #
  # Use GET, not HEAD, even though we only want the status. Some servers
  # reject or mishandle HEAD for pages that work with GET, so HEAD would
  # report good links as broken.
  #
  # Stop once the headers arrive. Net::HTTP reads the rest of the body into
  # memory when the block returns, even if we don't want it, and a small
  # compressed body can expand hugely. Throwing out of the block skips that
  # read, and Net::HTTP then closes the connection.
  # @param uri [URI::HTTP] the URL to check; we don't follow its redirects
  # @param headers [Hash{String=>String}] the request headers to send
  # @return [Net::HTTPResponse] the response; do not read its body
  def http_link_check(uri, headers)
    req_timeout = request_timeout_budget
    # Pin a public DNS result for each hop; checking the hostname alone
    # permits DNS rebinding and redirects into internal services.
    catch(:headers_received) do
      Timeout.timeout(req_timeout) do
        SsrfFilter.get(
          uri.to_s,
          **REQUEST_OPTIONS,
          headers: headers,
          resolver: @resolver,
          http_options: { open_timeout: connect_timeout(uri, req_timeout), read_timeout: req_timeout }
        ) { |response| throw :headers_received, response }
      end
    end
  end

  def deadline_exceeded?
    return false unless @max_total_duration

    now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    @deadline ||= now + @max_total_duration
    now >= @deadline
  end

  def request_timeout_budget
    return @timeout unless @max_total_duration

    now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    @deadline ||= now + @max_total_duration
    [@timeout.to_f, @deadline - now].min.clamp(0.001, @timeout.to_f)
  end

  # SsrfFilter tries each of a site's addresses in turn, so when we're skipping
  # dead sites, those tries share CONNECT_TIMEOUT.
  # @return [Float] seconds to try to connect to one address
  def connect_timeout(uri, req_timeout)
    return req_timeout unless @skip_dead_sites

    [CONNECT_TIMEOUT / @resolver.call(uri.hostname).size, req_timeout].min
  end

  def classify_response(uri, response, limit, headers)
    case response
    when Net::HTTPSuccess
      bot_challenge?(response) ? :inconclusive : :ok
    when Net::HTTPRedirection
      follow_redirect(uri, response['location'], limit, headers)
    when Net::HTTPServerError
      :server_error
    else
      code = response.code.to_i
      note_too_many_requests(uri) if code == 429
      NOT_THERE_CODES.include?(code) ? :not_there : :inconclusive
    end
  end

  # Did we get a bot challenge instead of the page?
  def bot_challenge?(response)
    CHALLENGE_HEADERS.any? { |name| response.key?(name) } ||
      CHALLENGE_COOKIE.match?(response['set-cookie'].to_s)
  end

  def follow_redirect(base_uri, location, limit, headers)
    return :inconclusive if location.blank?

    target_url = URI.join(base_uri.to_s, percent_encode_invalid(location)).to_s
    perform_request(target_url, limit - 1, headers)
  rescue URI::InvalidURIError
    :fail
  end

  # Percent-encode what a URL can't include (e.g., spaces and non-ASCII
  # characters), byte by byte. Some sites redirect to such locations, and
  # browsers follow them. We leave the rest alone, since changing it could
  # ask for a different page.
  # @param location [String] a redirect's Location header
  # @return [String]
  def percent_encode_invalid(location)
    location.b.gsub(INVALID_URI_CHARS) { |byte| format('%%%02X', byte.ord) }
  end

  # When running in the test suite with WebMock/VCR, unstubbed URLs in
  # unrelated tests raise NetConnectNotAllowedError or UnhandledHTTPRequestError.
  # Treat those as inconclusive so unrelated controller/detective tests are unaffected.
  def test_harness_blocked?(exception)
    name = exception.class.name
    name.include?('NetConnectNotAllowedError') ||
      name.include?('UnhandledHTTPRequestError')
  end

  def webmock_blocked_request_errors
    return [] unless defined?(WebMock::NetConnectNotAllowedError)

    [WebMock::NetConnectNotAllowedError]
  end
end
