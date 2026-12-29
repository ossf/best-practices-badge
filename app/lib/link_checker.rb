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
  # Match http:// or https:// URLs with at least 5 non-space characters
  # (consistent with Project#contains_url?). Closing parentheses are trimmed
  # in trim_url_delimiters so balanced parentheses inside URLs are preserved.
  URL_SCAN_REGEX = %r{https?://[^\s<>"']{5,}}

  # Trailing punctuation commonly adjacent to URLs in prose or markdown.
  TRAILING_PUNCTUATION = /[.,;:!?]+\z/

  # Visual cue for the automated broken-link markers: LINK + COLLISION.
  # Two single-code-point emoji-presentation glyphs, chosen for wide font and
  # screen-reader support. English words accompany it for accessibility.
  BROKEN_LINK_EMOJI = '🔗💥'

  # The broken-link marker we put at the start of a justification when a
  # URL in it becomes Final; one per URL. See
  # docs/broken_link_checking_plan.md, "The broken-link marker".
  # Captures: [1]=url, [2]=date first found failing.
  BROKEN_LINK_MARKER =
    %r{// #{BROKEN_LINK_EMOJI} Broken link \(FAILED\): <(https?://[^>]+)>, detected (\d{4}-\d{2}-\d{2})\.\s*}

  # A justification that starts with a marker. Mirrored in project-form.js.
  BROKEN_LINK_PREFIX_REGEX = /\A#{BROKEN_LINK_MARKER}/

  # The only responses that say the page isn't there (we believe them even if
  # the site uses bot challenges). Every other error response means "couldn't tell" (:inconclusive), because we must not take
  # away a badge merely because a site wouldn't answer *us*. Bot blockers use
  # many codes (e.g., Anubis lets each site choose), so we don't list them.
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

  DEFAULT_REDIRECT_LIMIT = 10
  DEFAULT_RETRIES = 2
  DEFAULT_TIMEOUT = 10
  USER_AGENT = 'OpenSSF-Best-Practices-Badge-LinkChecker/1.0'

  # SsrfFilter options that are the same for every request. We follow
  # redirects ourselves, so that each hop is checked.
  REQUEST_OPTIONS = {
    scheme_whitelist: %w[http https].freeze,
    max_redirects: 0,
    allow_unfollowed_redirects: true,
    headers: { 'User-Agent' => USER_AGENT }.freeze
  }.freeze

  # Seconds a verified URL status stays in the shared cross-request cache.
  # Kept short on purpose: the cached status is a latency optimization, and
  # the background batch still does the thorough periodic pass.
  URL_STATUS_CACHE_TTL = (ENV['BADGEAPP_LINK_STATUS_CACHE_TTL'] || (15 * 60)).to_i

  # Results we cache; we never cache a "couldn't tell" result.
  CACHEABLE_STATUSES = %i[ok fail].freeze

  # Hash of url => :ok/:fail that mirrors writes into Rails.cache, so a
  # user saving repeatedly does not re-verify the same URLs each time.
  # Only the check after a save uses this; the batch must not (its
  # evidence must come from its own, more thorough checks).
  class SharedStatusCache < Hash
    def []=(url, status)
      super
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

    # Build a status cache pre-seeded from Rails.cache for the given URLs.
    # Writes to the returned cache are mirrored into Rails.cache.
    # @param urls [Array<String>] URLs whose cached statuses to load
    # @return [SharedStatusCache] cache of url => :ok/:fail statuses
    def shared_status_cache(urls)
      cache = SharedStatusCache.new
      urls.each do |url|
        status = Rails.cache.read(status_cache_key(url))
        cache[url] = status if LinkChecker::CACHEABLE_STATUSES.include?(status)
      end
      cache
    end

    # Extract all active HTTP/HTTPS URLs from justification text.
    # Returns [] if text is blank or starts with '// ' (a comment).
    def extract_urls(text)
      return [] if text.blank? || text.start_with?('// ')

      scan_urls(text)
    end

    # The URLs a justification cites, except any a broken-link marker in
    # it covers (we've already acted on those; see the plan's "Markers
    # stop repeats").
    # @param text [String, nil] justification text
    # @return [Hash{String=>String}] normalized URL => URL as written
    def urls_in_justification(text)
      covered = marker_urls(text)
      extract_urls(strip_broken_link_markers(text))
        .index_by { |url| normalize_url(url) }
        .except(nil, *covered)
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
      rest = text.to_s.strip
      prefix = "// #{BROKEN_LINK_EMOJI} Broken link (FAILED): " \
               "<#{broken_url}>, detected #{date_str}"
      rest.present? ? "#{prefix}. #{rest}" : "#{prefix}."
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

    private

    def scan_urls(text)
      candidates = text.scan(URL_SCAN_REGEX).map { |u| trim_url_delimiters(u) }
      candidates.grep(%r{\Ahttps?://[^ ]{5}}).uniq
    end

    def trim_url_delimiters(url)
      cleaned = url.dup
      loop do
        if cleaned.match?(TRAILING_PUNCTUATION)
          cleaned.sub!(TRAILING_PUNCTUATION, '')
        elsif (cleaned.end_with?(')') && cleaned.count(')') > cleaned.count('(')) ||
              (cleaned.end_with?(']') && cleaned.count(']') > cleaned.count('['))
          cleaned.chop!
        else
          break
        end
      end
      cleaned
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
    timeout_result: RETRYABLE[:timeout]
  )
    @retries = retries
    @timeout = timeout
    @redirect_limit = redirect_limit
    @max_total_duration = max_total_duration
    @deadline = nil
    @cache = cache
    @resolver = resolver
    # Host => URLs skipped. Once a host answers 429 ("too many requests"),
    # we send it nothing more this run. Share it across one run's checkers.
    @stopped_hosts = stopped_hosts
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
    return :fail unless valid_http_url?(url)

    host = URI.parse(url).host
    if @stopped_hosts.key?(host)
      @stopped_hosts[host] += 1
      return :inconclusive
    end
    status = nil
    @retries.succ.times do
      status = perform_request(url, @redirect_limit)
      return status unless @conclusions.key?(status)
    end
    @conclusions[status]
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

  # @return [Symbol] :ok, :fail, :inconclusive, or a key of RETRYABLE
  # rubocop:disable-next Metrics/MethodLength, Metrics/AbcSize
  def perform_request(url, limit)
    return :inconclusive if deadline_exceeded?
    # Some sites redirect endlessly if you don't keep cookies, as we don't
    return :inconclusive if limit <= 0

    uri = URI.parse(url)
    return :fail unless valid_http_url?(url)

    response = http_link_check(uri)
    classify_response(uri, response, limit)
  rescue SsrfFilter::Error
    :fail
  rescue *webmock_blocked_request_errors
    :inconclusive
  rescue StandardError => e
    return :inconclusive if test_harness_blocked?(e) || deadline_exceeded? || maybe_our_network?(uri.hostname)

    TIMEOUT_ERRORS.any? { |error| e.is_a?(error) } ? :timeout : :no_answer
  end

  # Could a failure to connect be our network's fault instead of the site's?
  # It could if the site has only IPv6 addresses, since our network may not
  # support IPv6 (Heroku's Cedar generation doesn't), or if DNS itself broke.
  def maybe_our_network?(hostname)
    @resolver.call(hostname).none?(&:ipv4?)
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
  # @return [Net::HTTPResponse] the response; do not read its body
  def http_link_check(uri)
    req_timeout = request_timeout_budget
    # Pin a public DNS result for each hop; checking the hostname alone
    # permits DNS rebinding and redirects into internal services.
    catch(:headers_received) do
      Timeout.timeout(req_timeout) do
        SsrfFilter.get(
          uri.to_s,
          **REQUEST_OPTIONS,
          resolver: @resolver,
          http_options: { open_timeout: req_timeout, read_timeout: req_timeout }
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

  def classify_response(uri, response, limit)
    case response
    when Net::HTTPSuccess
      bot_challenge?(response) ? :inconclusive : :ok
    when Net::HTTPRedirection
      follow_redirect(uri, response['location'], limit)
    when Net::HTTPServerError
      :server_error
    else
      code = response.code.to_i
      @stopped_hosts[uri.host] ||= 0 if code == 429
      NOT_THERE_CODES.include?(code) ? :fail : :inconclusive
    end
  end

  # Did we get a bot challenge instead of the page?
  def bot_challenge?(response)
    CHALLENGE_HEADERS.any? { |name| response.key?(name) } ||
      CHALLENGE_COOKIE.match?(response['set-cookie'].to_s)
  end

  def follow_redirect(base_uri, location, limit)
    return :inconclusive if location.blank?

    target_url = URI.join(base_uri.to_s, location).to_s
    perform_request(target_url, limit - 1)
  rescue URI::InvalidURIError
    :fail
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
