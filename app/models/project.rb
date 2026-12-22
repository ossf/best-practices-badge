# frozen_string_literal: true

# Copyright 2015-2017, the Linux Foundation, IDA, and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'security_utils'

# rubocop:disable-next Metrics/ClassLength
class Project < ApplicationRecord
  has_many :additional_rights, dependent: :destroy
  cattr_accessor :skip_callbacks
  # We could add something like this:
  # + has_many :users, through: :additional_rights
  # but we don't, because we don't use the other information about those users.
  # We only need the user_ids and the additional_rights table has that.

  using SymbolRefinements

  include PgSearch::Model # PostgreSQL-specific text search
  include LevelConversion # Shared level name/number conversion

  # Cache key for the total (unfiltered) number of projects shown on the
  # projects index. The count is cached to avoid a COUNT(*) on every
  # index/pagination request; see ProjectsController and docs/pagy-43.md.
  INDEX_COUNT_CACHE_KEY = 'projects/index/count'

  # Return the total number of projects, cached for +ttl+ to avoid a COUNT(*)
  # on every unfiltered index/pagination request (which matters most for
  # rapid crawler "next page" walks).
  # @param ttl [ActiveSupport::Duration, Integer] cache lifetime
  # @return [Integer] total number of projects
  def self.cached_index_count(ttl)
    Rails.cache.fetch(INDEX_COUNT_CACHE_KEY, expires_in: ttl) { count }
  end

  # When did we add met_justification_required?
  STATIC_ANALYSIS_JUSTIFICATION_REQUIRED_DATE =
    Time.iso8601('2017-04-25T00:00:00Z')

  # When did we first show an explicit license for the data
  # (CC-BY-3.0+)?
  ENTRY_LICENSE_EXPLICIT_DATE = Time.iso8601('2017-02-20T12:00:00Z')

  # When did we switch to CDLA-Permissive-2.0?
  ENTRY_LICENSE_CDLA_PERMISSIVE_20_DATE = Time.iso8601('2024-08-23T12:00:00Z')

  # Validation accepts ONLY integers - status values are stored as smallint (0-3).
  # Conversion between integers and strings happens at system boundaries:
  #
  # Data flow:
  # 1. Form submit: User sees 'Met' → submits 'Met' → controller converts to 3 → model stores 3
  # 2. Form display: Model has 3 → view helper converts to 'Met' → user sees 'Met'
  # 3. Internal code: Always uses integers (0=?, 1=Unmet, 2=N/A, 3=Met)
  #
  # Benefits:
  # - Simplicity: Validation, business logic, and tests use one type (integers)
  # - Security: Invalid values fail validation; database constraints provide defense-in-depth
  # - Performance: Smaller storage (2 bytes vs ~8 bytes), faster comparisons
  # - Clarity: Internal code matches database schema
  STATUS_CHOICE_WITHOUT_NA = [
    CriterionStatus::UNKNOWN, CriterionStatus::MET, CriterionStatus::UNMET
  ].freeze
  STATUS_CHOICE_WITH_NA = (STATUS_CHOICE_WITHOUT_NA + [CriterionStatus::NA]).freeze
  MIN_SHOULD_LENGTH = 5
  MAX_TEXT_LENGTH = 8192 # Arbitrary maximum to reduce abuse
  MAX_SHORT_STRING_LENGTH = 254 # Arbitrary maximum to reduce abuse

  IN_STATUS_CHOICE_WITH_NA = { in: STATUS_CHOICE_WITH_NA }.freeze
  IN_STATUS_CHOICE_WITHOUT_NA = { in: STATUS_CHOICE_WITHOUT_NA }.freeze
  MAXIMUM_IS_MAX_TEXT_LENGTH = { maximum: MAX_TEXT_LENGTH }.freeze
  MAXIMUM_IS_MAX_SHORT_STRING_LENGTH = { maximum: MAX_SHORT_STRING_LENGTH }.freeze

  # All badge level internal names *including* in_progress
  # NOTE: If you add a new level, modify compute_tiered_percentage
  BADGE_LEVELS = (['in_progress'] + Sections::METAL_LEVEL_NAMES).freeze

  # Baseline badge level names indexed by rank (same pattern as BADGE_LEVELS).
  # BADGE_LEVEL_RANK maps level names to rank integers; these arrays invert
  # that mapping so rank -> name lookups are O(1).
  # Index 0 = 'in_progress' (rank 0 = no badge), 1 = 'baseline-1', etc.
  BASELINE_BADGE_LEVELS = (['in_progress'] + Sections::BASELINE_LEVEL_NAMES).freeze

  # All criteria series (metal and baseline)
  CRITERIA_SERIES = {
    metal: Sections::METAL_LEVEL_NAMES,
    baseline: Sections::BASELINE_LEVEL_NAMES
  }.freeze

  # All completed badge levels including baseline
  ALL_BADGE_LEVELS = (CRITERIA_SERIES[:metal] + CRITERIA_SERIES[:baseline]).freeze

  # All badge level internal names that indicate *completion*,
  # so COMPLETED_BADGE_LEVELS[0] is 'passing'.
  # Note: This is the *internal* lowercase name, e.g., for field names.
  # For *printed* names use t("projects.form_early.level.#{level}")
  # Note that drop() does NOT mutate the original value.
  COMPLETED_BADGE_LEVELS = BADGE_LEVELS.drop(1).freeze

  # All badge levels as IDs. Useful for enumerating "all levels" as:
  # Project::LEVEL_IDS.each do |level| ... end
  LEVEL_ID_NUMBERS = (0..(COMPLETED_BADGE_LEVELS.length - 1))
  LEVEL_IDS = LEVEL_ID_NUMBERS.map(&:to_s)

  # Mapping from URL-friendly names to internal level IDs
  # Internal level IDs ('0', '1', '2') are used for:
  #   - YAML criteria keys (criteria/criteria.yml)
  #   - I18n translation keys (criteria.0.*, criteria.1.*, etc.)
  #   - Database field suffixes (badge_percentage_0, badge_percentage_1, etc.)
  # URL-friendly names ('passing', 'silver', 'gold') are used for:
  #   - User-facing URLs (/projects/123/passing)
  #   - Routing and redirects
  LEVEL_NAME_TO_NUMBER = {
    'passing' => '0',
    'silver' => '1',
    'gold' => '2'
  }.freeze

  # SECURITY: Helper to bundle sanitization and parameterization.
  # Defined early so it is available to scopes.
  def self.prefix_match(column_name, text)
    safe_text = "#{sanitize_sql_like(text)}%"
    arel_table[column_name].matches(safe_text)
  end

  # \z, not \Z: \Z also matches before a final newline.
  GITHUB_PATTERN = %r{
    \Ahttps://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/?\z
  }x

  # @param url [String, nil] a repository URL
  # @return [String, nil] "ACCOUNT/REPO" as GitHub's API wants it, or nil if
  #   it isn't a GitHub repo URL. The API doesn't accept the ".git" that
  #   some URLs end with, so we remove it.
  def self.github_path(url)
    match = GITHUB_PATTERN.match(url)
    "#{match[1]}/#{match[2].delete_suffix('.git')}" if match
  end

  # Reverse mapping: internal level ID to URL-friendly name
  LEVEL_NUMBER_TO_NAME = {
    '0' => 'passing',
    '1' => 'silver',
    '2' => 'gold',
    0 => 'passing',
    1 => 'silver',
    2 => 'gold'
  }.freeze

  # IMPORTANT: When adding new fields to this list, you MUST also add them
  # to the appropriate field selection lists in projects_controller.rb:
  #   - PROJECT_BASE_FIELDS (for show/edit pages)
  #   - HTML_INDEX_FIELDS (for projects listing)
  #   - FEED_DISPLAY_FIELDS (for Atom feeds)
  #   - BADGE_PROJECT_FIELDS (for badge SVG endpoints)
  # Without this, views will get nil for the field even though the database has a value.
  PROJECT_OTHER_FIELDS = %i[
    name description homepage_url repo_url cpe implementation_languages
    license general_comments user_id lock_version
    level additional_rights_changes entry_locale
  ].freeze
  PROJECT_USER_ID_REPEAT = %i[user_id_repeat].freeze # Repeat to change owner

  ALL_CRITERIA_STATUS = Criteria.all.map(&:status).freeze
  # Pre-computed status field names as frozen strings for JSON serialization
  # Avoids repeated .to_s allocations in hot path (_project.json.jbuilder)
  ALL_CRITERIA_STATUS_STRINGS = ALL_CRITERIA_STATUS.map(&:to_s).freeze

  ALL_CRITERIA_JUSTIFICATION = Criteria.all.map(&:justification).freeze
  ALL_CRITERIA_JUSTIFICATION_STRINGS =
    ALL_CRITERIA_JUSTIFICATION.map(&:to_s).freeze

  # Columns that record how *we* run the badging process, as opposed to
  # anything about the project or its owner.  The published JSON is meant
  # to describe the project; when we last emailed someone about it, how
  # many delivery attempts we have made, and which edit form they have
  # opened are our business, not the reader's.
  #
  # Adding a column does NOT normally belong here.  New project data
  # should appear in the JSON without anyone having to ask, which is why
  # this is a list of what to withhold rather than a list of what to
  # publish.  Add to it only when a column answers "what has the badge
  # application done lately", not "what is this project like".
  #
  # A Set built once at startup: the JSON view consults it for every one
  # of a project's 450 columns, on every cache miss.
  #
  # These are also, not by coincidence, the columns whose change cannot
  # make any cached page stale, since nothing cached shows them.  That
  # makes this list the natural starting point for deciding which writes
  # must purge the CDN; see docs/cdn-cache-not-logged-in.md section 11.
  BOOKKEEPING_FIELDS = (
    %w[
      lock_version
      last_link_check_at
      last_reminder_at disabled_reminders
      unreported_badge_loss unreported_baseline_badge_loss
      unreported_badge_warning unreported_baseline_badge_warning
      last_loss_sent_at last_warning_sent_at
      loss_send_attempts warning_send_attempts
      pending_broken_link_notifications
      broken_link_notification_send_attempts
      badge_warning_effective_date repo_github_account_id
    ] + Sections::LEVEL_SAVED_FLAGS.values.map(&:to_s)
  ).to_set.freeze
  # Achievement status fields are internal tracking fields that keep raw integer values
  # (not converted to/from strings like criteria status fields)
  ACHIEVEMENT_STATUS_FIELDS = %i[
    achieve_passing_status achieve_silver_status
  ].freeze
  PROJECT_PERMITTED_FIELDS = (PROJECT_OTHER_FIELDS + ALL_CRITERIA_STATUS +
                              ALL_CRITERIA_JUSTIFICATION +
                              PROJECT_USER_ID_REPEAT).freeze

  # Pre-computed hash for badge percentage field name lookups (memory optimization)
  # Maps level names/numbers to their corresponding database field symbols
  # Computed from existing constants to avoid duplication and stay in sync
  # Disable cop for do...end with chained .freeze (required for frozen constant)
  # rubocop:disable-next Style/MethodCalledOnDoEndBlock
  BADGE_PERCENTAGE_FIELD_NAMES =
    {}.tap do |hash|
      # Add metal level mappings (both name and number forms)
      LEVEL_NAME_TO_NUMBER.each do |name, number|
        field_name = :"badge_percentage_#{number}"
        hash[name] = field_name
        hash[number] = field_name
      end
      # Add baseline level mappings - explicit to match actual field names
      CRITERIA_SERIES[:baseline].each_with_index do |level, index|
        hash[level] = :"badge_percentage_baseline_#{index + 1}"
      end
    end.freeze

  # Pre-computed grouping of criteria by normalized panel names (memory optimization)
  # Nested hash: level => normalized_panel_name => array of criteria
  # Normalized panel names are lowercase with spaces removed (e.g., 'changecontrol')
  # This eliminates repeated string operations and array allocations in get_satisfaction_data
  # rubocop:disable-next Style/MethodCalledOnDoEndBlock
  CRITERIA_BY_PANEL =
    {}.tap do |hash|
      # Include metal levels (0, 1, 2)
      LEVEL_IDS.each do |level|
        # Group criteria by normalized panel name for this level
        hash[level] =
          Criteria[level].values.group_by do |criterion|
            criterion.major.downcase.delete(' ')
          end.transform_values(&:freeze).freeze
      end
      # Include baseline levels (baseline-1, baseline-2, baseline-3)
      Sections::BASELINE_LEVEL_NAMES.each do |level|
        # For baseline levels, group by minor category (not major)
        hash[level] =
          Criteria[level].values.group_by do |criterion|
            criterion.minor.downcase.delete(' ')
          end.transform_values(&:freeze).freeze
      end
    end.freeze

  # Returns the database field name for a level's badge percentage
  # Handles mapping from level names (with hyphens) to valid field names
  # Uses pre-computed hash for O(1) lookup with fallback for unknown levels
  # @param level [String] 'passing', 'silver', 'gold', 'baseline-1', etc.
  # @return [Symbol] field name like :badge_percentage_0 or :badge_percentage_baseline_1
  def badge_percentage_field_name(level)
    level_str = level.to_s
    # Use pre-computed hash for known levels (O(1) lookup)
    BADGE_PERCENTAGE_FIELD_NAMES[level_str] ||
      # Fallback: convert hyphen to underscore for unknown baseline levels
      :"badge_percentage_#{level_str.tr('-', '_')}"
  end

  # Convenience method to get badge percentage for a level
  # @param level [String] criteria level name
  # @return [Integer] percentage value
  def badge_percentage_for(level)
    self[badge_percentage_field_name(level)] || 0
  end

  # Convenience method to set badge percentage for a level
  # @param level [String] criteria level name
  # @param value [Integer] percentage value
  # @return [void]
  def set_badge_percentage(level, value)
    self[badge_percentage_field_name(level)] = value
  end

  default_scope { order(:created_at) }

  scope :created_since, ->(time) { where(created_at: time..) }

  scope :gteq, ->(floor) { where(tiered_percentage: floor.to_i..) }

  scope :in_progress, -> { lteq(99) }

  scope :lteq, ->(ceiling) { where(tiered_percentage: ..ceiling.to_i) }

  scope :passing, -> { gteq(100) }

  # Standard SQL (not a regex), for portability. LIKE has no "optional".
  scope :on_github, lambda {
    where("repo_url LIKE 'https://github.com/%' OR repo_url LIKE 'http://github.com/%'")
  }

  # See docs/github-edit-rights.md.
  scope :lacking_github_account_id, -> { on_github.where(repo_github_account_id: nil) }

  scope :recently_updated, (
    lambda do
      # The "includes" here isn't ideal.
      # Originally we used "eager_load" on :user, but
      # "eager_load" forces a load of *all* fields per a bug in Rails:
      # https://github.com/rails/rails/issues/15185
      # Switching to ".includes" fixes the bug, though it means we do 2
      # database queries instead of just one.
      # We could use the gem "rails_select_on_includes" to fix this bug:
      # https://github.com/alekseyl/rails_select_on_includes
      # but that's something of a hack.
      # If a totally-cached feed is used, then the development environment
      # will complain as follows:
      # GET /feed
      # AVOID eager loading detected
      #   Project => [:user]
      #   Remove from your finder: :includes => [:user]
      # However, you *cannot* simply remove the includes, because
      # when the feed is *not* completely cached, the code *does* need
      # this user data.
      limit(50).reorder(updated_at: :desc, id: :asc).includes(:user)
    end
  )

  # prefix query (old search system)
  # SECURITY: We use Arel .matches here specifically to ensure DB-level
  # parameterization of user input.
  scope :text_search, (
    lambda do |text|
      where(
        Project.prefix_match(:name, text).or(
          Project.prefix_match(:homepage_url, text)
        ).or(
          Project.prefix_match(:repo_url, text)
        )
      )
    end
  )

  # SECURITY: Fail-fast smoke test to ensure SQL parameterization.
  # This runs once when the class is loaded.
  # Note: .to_sql is a read-only metadata operation, no DB is called.
  SecurityUtils.security_assertion(
    text_search("test' OR 1=1").to_sql.include?("''"),
    'text_search scope has an SQL injection bypass!'
  )

  # Search for exact match on URL
  # (home page, repo, and maybe package URL someday)
  # We have indexes on each of these columns, so this will be fast.
  # We remove trailing space and slash to make it quietly "work as expected".
  scope :url_search, (
    lambda do |url|
      clean_url = url.chomp(' ').chomp('/')
      where('homepage_url = ? OR repo_url = ?', clean_url, clean_url)
    end
  )

  # Use PostgreSQL-specific text search mechanism
  # There are many options we aren't currently using; for more info, see:
  # https://github.com/Casecommons/pg_search
  pg_search_scope(
    :search_for,
    against: %i[name homepage_url repo_url description]
    # using: { tsearch: { any_word: true } }
  )

  scope :updated_since, ->(time) { where(updated_at: time..) }

  # Record information about a project.
  # We'll also record previous versions of information:
  has_paper_trail

  before_validation :normalize_entry_locale
  before_save :update_badge_percentages, unless: :skip_callbacks

  # Invalidate the cached unfiltered index count whenever a project is added
  # or removed (edits never change the total). Best-effort per process: with
  # the production :memory_store this clears the entry only in the process
  # that runs it, so the cache TTL remains the cross-process bound.
  after_commit :bust_index_count_cache, on: %i[create destroy]

  # A project is associated with a user (optional: user_id may be NULL in DB)
  belongs_to :user, optional: true
  delegate :name, to: :user, prefix: true # Support "user_name"
  delegate :nickname, to: :user, prefix: true # Support "user_nickname"

  # For these fields we'll have just simple validation rules.
  # We'll rely on Rails' HTML escaping system to counter XSS.
  validates :name, length: MAXIMUM_IS_MAX_SHORT_STRING_LENGTH, text: true
  validates :description, length: MAXIMUM_IS_MAX_TEXT_LENGTH, text: true
  validates :license, length: MAXIMUM_IS_MAX_SHORT_STRING_LENGTH, text: true
  validates :general_comments, text: true
  # NOTE: Use allow_blank (not allow_nil) for form fields. HTML forms submit
  # empty string ("") for blank inputs, not nil. allow_blank handles both.
  validates :entry_locale,
            inclusion: { in: Rails.application.config.valid_locale_strings },
            allow_blank: true

  # We'll do automated analysis on these URLs, which means we will *download*
  # from URLs provided by untrusted users.  Thus we'll add additional
  # URL restrictions to counter tricks like http://ACCOUNT:PASSWORD@host...
  # and http://something/?arbitrary_parameters

  validates :repo_url, url: true, length: MAXIMUM_IS_MAX_SHORT_STRING_LENGTH,
                       uniqueness: { allow_blank: true }
  validates :homepage_url,
            url: true,
            length: MAXIMUM_IS_MAX_SHORT_STRING_LENGTH
  validate :need_a_base_url

  # Comma-separated list.  This is very generous in what characters it
  # allows in a programming language name, but restricts it to ASCII and omits
  # problematic characters that are very unlikely in a name like
  # <, >, &, ", brackets, and braces.  This handles language names like
  # JavaScript, C++, C#, D-, and PL/I.  A space is optional after a comma.
  # We have to allow embedded spaces, e.g., "Jupyter Notebook".
  VALID_LANGUAGE_LIST =
    %r{\A(|-| ([A-Za-z0-9!\#$%'()*+.\/\:;=?@\[\]^~ -]+
        (,\ ?[A-Za-z0-9!\#$%'()*+.\/\:;=?@\[\]^~ -]+)*))\Z}x
  validates :implementation_languages,
            length: MAXIMUM_IS_MAX_SHORT_STRING_LENGTH,
            format: {
              with: VALID_LANGUAGE_LIST,
              message: :comma_separated_list
            }

  validates :cpe,
            length: MAXIMUM_IS_MAX_SHORT_STRING_LENGTH,
            format: {
              with: /\A(cpe:.*)?\Z/,
              message: :begin_with_cpe
            }

  validates :user_id,
            numericality: {
              only_integer: true,
              greater_than_or_equal_to: 1
            }

  Criteria.each_value do |criteria|
    criteria.each_value do |criterion|
      if criterion.na_allowed?
        validates criterion.name.status, inclusion: IN_STATUS_CHOICE_WITH_NA
      else
        validates criterion.name.status, inclusion: IN_STATUS_CHOICE_WITHOUT_NA
      end
      validates criterion.name.justification,
                length: {
                  maximum: MAX_TEXT_LENGTH,
                  if: lambda { |project|
                    project.justification_exceeds_max_length?(
                      criterion.name.justification
                    )
                  }
                },
                text: true
    end
  end

  # Return a string representing the additional rights on this project.
  # Currently it's just a (possibly empty) list of user ids from
  # AdditionalRight.  If AdditionalRights gains different kinds of rights
  # (e.g., to spec additional owners), this method will need to be tweaked.
  # Returns string representation of additional rights user IDs for this project.
  # @return [String] sorted array of user IDs as string
  def additional_rights_to_s
    # "distinct" shouldn't be needed; it's purely defensive here
    list = AdditionalRight.for_project(id).distinct.pluck(:user_id)
    list.sort.to_s # Use list.sort.to_s[1..-2] to remove surrounding [ and ]
  end

  # Returns string representing badge level based on tiered_percentage.
  # Assumes tiered_percentage is correct. Returns 'in_progress' if not passing yet.
  # See method badge_level if you want 'in_progress' for < 100.
  # See method badge_value if you want the specific percentage for in_progress.
  # @return [String] badge level ('in_progress', 'passing', 'silver', or 'gold')
  def badge_level
    # This is *integer* division, so it truncates.
    BADGE_LEVELS[tiered_percentage / 100]
  end

  # Calculates badge percentage for a specific level.
  # @param level [String, Integer] the badge level to calculate for
  # @return [Integer] percentage (0-100) of criteria met for this level
  def calculate_badge_percentage(level)
    active = Criteria.active(level)
    met = active.count { |criterion| enough?(criterion) }
    to_percentage met, active.size
  end

  # Checks if text contains a URL anywhere in the (justification) text.
  # Note: This regex needs to be logically the same as the one used in the
  # client-side badge calculation, or it may confuse some users.
  # See app/assets/javascripts/*.js function "containsURL".
  #
  # Note that we do NOT need to validate these URLs, because the BadgeApp
  # 1. escapes these (as part of normal processing) against XSS attacks, and
  # 2. does not traverse these URLs in its automated processing.
  # Thus, this rule is intentionally *not* strict at all.  Contrast this
  # with the intentionally strict validation of the project and repo URLs,
  # which *are* traversed by BadgeApp and thus need to be much more strict.
  #
  # @param text [String, nil] the text to check for URLs
  # @return [Boolean] true if text contains a URL matching the pattern
  def contains_url?(text)
    return false if !text || text.start_with?('// ')

    text =~ %r{https?://[^/. ]+\.[^ ]}
  end

  delegate :extract_urls, to: :LinkChecker

  # Returns symbol indicating the status of a particular criterion in this project.
  # Return values:
  # - :criterion_passing - 'Met' (or 'N/A' if applicable) selected with required justification
  # - :criterion_failing - 'Unmet' selected for a MUST criterion
  # - :criterion_barely - 'Unmet' selected for SHOULD/SUGGESTED with required justification
  # - :criterion_url_required - 'Met' selected but required URL missing in justification
  # - :criterion_justification_required - Required justification missing for selection
  # - :criterion_unknown - Criterion left at default value
  #
  # This method is mirrored in assets/project-form.js as getCriterionResult.
  # If you change this method, change getCriterionResult accordingly.
  # @param criterion [Criteria] the criterion to evaluate
  # @return [Symbol] status symbol indicating criterion state
  def get_criterion_result(criterion)
    status = self[criterion.name.status]
    justification = self[criterion.name.justification]
    return :criterion_unknown if status == CriterionStatus::UNKNOWN
    return get_met_result(criterion, justification) if status == CriterionStatus::MET
    return get_unmet_result(criterion, justification) if status == CriterionStatus::UNMET

    get_na_result(criterion, justification)
  end

  # Returns satisfaction data for a specific level and panel.
  # @param level [String, Integer] the badge level
  # @param panel [String] the panel name to filter criteria
  # @return [Hash] hash with :text and :color keys, or nil if no criteria
  def get_satisfaction_data(level, panel)
    # Use precomputed nested hash to avoid string operations and array allocations
    total = CRITERIA_BY_PANEL.dig(level, panel) || []
    return if total.empty? # Don't show 0/0

    passing = total.count { |criterion| enough?(criterion) }
    {
      text: "#{passing}/#{total.size}",
      color: get_color(passing / [1, total.size.to_f].max)
    }
  end

  # Returns the badge value: 0..99 (percentage) if in progress,
  # else returns 'passing', 'silver', or 'gold'.
  # Presumes that tiered_percentage has already been calculated.
  # See method badge_level if you want 'in_progress' for < 100.
  # @return [Integer, String] percentage (0-99) or badge level string
  def badge_value
    if tiered_percentage < 100
      tiered_percentage
    else
      # This is *integer* division, so it truncates.
      BADGE_LEVELS[tiered_percentage / 100]
    end
  end

  # Returns the highest currently achieved baseline badge level.
  # Checks all three baseline levels (3, 2, 1) and returns the highest
  # with 100% completion, or 'in_progress' if none are complete.
  # Note: Only current percentage matters; past achievements (achieved_at
  # timestamps) don't count since badges can be lost if criteria change.
  # @return [String] 'baseline-3', 'baseline-2', 'baseline-1', or 'in_progress'
  def baseline_badge_level
    if badge_percentage_baseline_3 == 100
      'baseline-3'
    elsif badge_percentage_baseline_2 == 100
      'baseline-2'
    elsif badge_percentage_baseline_1 == 100
      'baseline-1'
    else
      'in_progress'
    end
  end

  # Returns the badge value for baseline series.
  # Similar to badge_value but for the baseline badge.
  # Returns the highest achieved level, or a percentage badge for in_progress.
  # @return [String] badge level name ('baseline-1', 'baseline-2', 'baseline-3')
  #   or 'baseline-pct-XX' for in_progress
  def baseline_badge_value
    level = baseline_badge_level
    if level == 'in_progress'
      pct = badge_percentage_for('baseline-1')
      "baseline-pct-#{pct}"
    else
      level
    end
  end

  # Returns this project's image src URL for its badge image (SVG).
  # - If project entry changed recently: returns /badge_static value for immediate accuracy
  # - If project entry NOT changed recently: returns /projects/:id/badge for correct README usage
  # This ensures users see correct results while encouraging proper URL usage.
  # @return [String] URL path for the badge image
  def badge_src_url
    if updated_at > 24.hours.ago # Has this entry changed relatively recently?
      "/badge_static/#{badge_value}"
    else
      "/projects/#{id}/badge"
    end
  end

  # Returns this project's image src URL for its baseline badge image (SVG).
  # - If project entry changed recently: returns /badge_static value for immediate accuracy
  # - If project entry NOT changed recently: returns /projects/:id/baseline for correct README usage
  # This ensures users see correct results while encouraging proper URL usage.
  # @return [String] URL path for the baseline badge image
  def baseline_badge_src_url
    if updated_at > 24.hours.ago
      "/badge_static/#{baseline_badge_value}"
    else
      "/projects/#{id}/baseline"
    end
  end

  # Checks if user should be notified to update static_analysis criterion.
  # Flashes message if user is updating for the first time since we added
  # met_justification_required to that criterion.
  # @param level [String, Integer] the badge level to check
  # @return [Boolean] true if notification should be shown
  def notify_for_static_analysis?(level)
    status = self[Criteria[level][:static_analysis].name.status]
    result = get_criterion_result(Criteria[level][:static_analysis])
    updated_at < STATIC_ANALYSIS_JUSTIFICATION_REQUIRED_DATE &&
      status == CriterionStatus::MET && result == :criterion_justification_required
  end

  # Sends owner an email when they add a new project.
  # @return [Mail::Message] the delivered email message
  def send_new_project_email
    ReportMailer.email_new_project_owner(self).deliver_now
  end

  # Checks if we should show an explicit license for the data.
  # Old entries did not set a license; we only show entry licenses
  # if the updated_at field indicates there was agreement to it.
  # @return [Boolean] true if entry license should be displayed
  def show_entry_license?
    updated_at >= ENTRY_LICENSE_EXPLICIT_DATE
  end

  # Checks if we should show CDLA-Permissive-2.0 license.
  # @return [Boolean] true if CDLA-Permissive-2.0 license should be displayed
  def show_cdla_permissive_20_license?
    updated_at >= ENTRY_LICENSE_CDLA_PERMISSIVE_20_DATE
  end

  # Determines which field to display for the data license.
  # Uses the project's last updated_at value to return the name of the
  # field in i18n "projects.show" to display as the license.
  # @return [String] i18n field name for the appropriate license
  def data_license_field
    if show_cdla_permissive_20_license?
      'cdla_permissive_20_html'
    elsif show_entry_license?
      'cc_by_3plus_html'
    else
      # This is older data and the user didn't indicate anything,
      # so the "terms of use" of CII apply, which said that unless
      # otherwise noted it's released under CC-BY-3.0 only.
      'cc_by_3only_html'
    end
  end

  # Updates the badge percentage for a given level and relevant event datetime.
  # Level is expressed as a number (0=passing). Presumes lower-level percentages
  # are already calculated if relevant.
  # @param level [String, Integer] the badge level (0=passing, 1=silver, 2=gold)
  # @param current_time [Time] the current time for timestamp updates
  # @return [void]
  def update_badge_percentage(level, current_time)
    old_badge_percentage = badge_percentage_for(level)
    update_prereqs(level) if level_to_number(level).nonzero?
    set_badge_percentage(level, calculate_badge_percentage(level))
    update_passing_times(level, old_badge_percentage, current_time)
  end

  # Computes the 'tiered percentage' value 0..300.
  # Gives partial credit, but only if you've completed a previous level.
  # @return [Integer] tiered percentage (0-99, 100-199, or 200-299)
  def compute_tiered_percentage
    if badge_percentage_0 < 100
      badge_percentage_0
    elsif badge_percentage_1 < 100
      badge_percentage_1 + 100
    else
      badge_percentage_2 + 200
    end
  end

  # Updates the tiered_percentage field with computed value.
  # @return [Integer] the updated tiered percentage
  def update_tiered_percentage
    self.tiered_percentage = compute_tiered_percentage
  end

  # Computes the baseline 'tiered percentage' value 0..300.
  # Gives partial credit, but only if you've completed a previous level.
  # - 0-99: working on baseline-1
  # - 100-199: passed baseline-1, working on baseline-2
  # - 200-299: passed baseline-1 & 2, working on baseline-3
  # - 300: completed all three baseline levels
  # @return [Integer] baseline tiered percentage (0-300)
  def compute_baseline_tiered_percentage
    pct1 = badge_percentage_baseline_1 || 0
    pct2 = badge_percentage_baseline_2 || 0
    pct3 = badge_percentage_baseline_3 || 0
    if pct1 < 100
      pct1
    elsif pct2 < 100
      pct2 + 100
    else
      pct3 + 200
    end
  end

  # Updates the baseline_tiered_percentage field with computed value.
  # @return [Integer] the updated baseline tiered percentage
  def update_baseline_tiered_percentage
    self.baseline_tiered_percentage = compute_baseline_tiered_percentage
  end

  # Updates the badge percentages for all levels.
  # Creates a single datetime value for consistency across all level updates.
  # @return [void]
  def update_badge_percentages
    # Create a single datetime value so that they are consistent
    current_time = Time.now.utc
    # Update metal series (passing, silver, gold)
    Project::LEVEL_IDS.each do |level|
      update_badge_percentage(level, current_time)
    end
    # Update baseline series (baseline-1, baseline-2, baseline-3)
    Project::CRITERIA_SERIES[:baseline].each do |level|
      update_badge_percentage(level, current_time)
    end
    update_tiered_percentage # Update metal 'tiered_percentage' (0..300)
    update_baseline_tiered_percentage # Update baseline 'baseline_tiered_percentage' (0..300)
  end

  # Returns owning user's name for display purposes.
  # @return [String, nil] user name or nickname for display
  def user_display_name
    user_name || user_nickname
  end

  # Asks GitHub which account (user or organization) has our repo right now.
  # @return [Integer, nil] its ID, 0 if GitHub says there's no such public
  #   repo, or nil if GitHub didn't answer
  def current_repo_github_account_id
    path = Project.github_path(repo_url&.sub(/\Ahttp:/, 'https:'))
    return if path.nil?

    Octokit::Client.new.repository(path).to_h.dig(:owner, :id)
  rescue Octokit::NotFound
    0
  rescue Octokit::Error, Faraday::Error => e # Faraday: network errors
    Rails.logger.info "No GitHub account ID for #{path}: #{e.class}"
    nil
  end

  # Is this the GitHub account that had our repo when we recorded it?
  # See "Enforcing and non-enforcing modes" in docs/github-edit-rights.md.
  # @param account_id [Integer, nil] GitHub account that has the repo now
  # @return [Boolean] true if it's okay to trust GitHub's permissions
  def repo_github_account_id_ok?(account_id)
    # Nobody else can have the entry owner's own GitHub account ID.
    return true if user&.provider == 'github' && user.uid == account_id.to_s
    return repo_github_account_id == account_id if repo_github_account_id

    ENV['BADGEAPP_ALLOW_EMPTY_GITHUB_ACCOUNT_ID'] == 'true'
  end

  # Records the GitHub account ID of projects that don't have one or, given
  # an id, of that project even if it does. This trusts whoever has the
  # GitHub name now; see docs/github-edit-rights.md.
  # @param id [Integer, String, nil] only do this project
  # @param pause [Numeric] seconds between requests. GitHub allows 5000/hour
  #   per app key, and staging and production may share one.
  # @yield [project, new_id] each project after we've saved what GitHub said
  # @return [void]
  # rubocop:disable-next Rails/SkipsModelValidations
  def self.fill_github_account_ids(id: nil, pause: 5)
    projects = id ? on_github.where(id: id) : lacking_github_account_id
    projects.select(:id, :repo_url, :repo_github_account_id).find_each do |project|
      new_id = project.current_repo_github_account_id
      # Save each answer right away. This is bookkeeping, not a user change,
      # so change neither updated_at nor lock_version (which would make
      # someone's open edit form fail): update_all with an array, unlike
      # with a hash, doesn't change lock_version. Check repo_url in case
      # someone just changed it.
      # Don't replace an old ID with "no answer" (nil) or "not found" (0).
      # Keeping a real ID on "not found" is deliberate: if the repo comes
      # back in the same account (e.g., Alice made it private for a while),
      # it still matches, while Mallory's recreated repo still doesn't.
      # Recording 0 would gain nothing and lock out Alice's collaborators.
      # See docs/github-edit-rights.md.
      if new_id && (new_id.nonzero? || project.repo_github_account_id.nil?)
        where(id: project.id, repo_url: project.repo_url)
          .update_all(['repo_github_account_id = ?', new_id])
      end
      yield project, new_id if block_given?
      sleep pause
    end
  end

  # Updates badge percentages for all project entries.
  # Use this after badging rules have changed. We precalculate and store
  # percentages in the database for speed, but rule changes don't automatically
  # Batch size for the whole-table recalc loops below. A `projects` row is
  # extremely wide (>400 columns, about half of them text: every criterion's status
  # and justification across all levels), so each loaded Project object is
  # large. find_each's default batch of 1000 keeps ~1000 of these giants alive
  # at once, peaking over 1GB and OOM-killing a standard 512MB dyno (R14/R15,
  # SIGKILL/exit 137) -- which silently aborts these migrations. A small batch
  # bounds the working set so the recalc fits in a normal dyno.
  BULK_RECALC_BATCH_SIZE = 100

  # update the precalculated values.
  # NOTE: No emails are sent to badge losers or gainers — email notification
  # only happens through the controller's normal save flow.
  # @param levels [Array<String>] array of levels to update
  # @raise [TypeError] if levels is not an Array
  # @raise [ArgumentError] if any level is invalid
  # @return [void]
  # rubocop:disable-next Metrics/MethodLength, Metrics/AbcSize
  def self.update_all_badge_percentages(levels, notify_losses: true)
    raise TypeError, 'levels must be an Array' unless levels.is_a?(Array)

    levels.each do |l|
      raise ArgumentError, "Invalid level: #{l}" unless l.in? Criteria.keys
    end
    Project.skip_callbacks = true
    changed = 0
    Project.find_each(batch_size: BULK_RECALC_BATCH_SIZE) do |project|
      modified = false
      project.with_lock do
        # Snapshot current badge levels before recalculation so we can
        # record any losses for later notification.
        old_metal_level = project.badge_level
        old_baseline_level = project.baseline_badge_level
        # Create a single datetime value so that they are consistent
        current_time = Time.now.utc
        levels.each do |level|
          project.update_badge_percentage(level, current_time)
        end
        project.update_tiered_percentage
        project.update_baseline_tiered_percentage
        if notify_losses
          record_pending_losses(project, old_metal_level, old_baseline_level)
        end
        # Ask before writing; afterward the record reports no changes.
        # Most projects in a typical recalculation are untouched, and
        # writing nothing is both faster and one less CDN purge.
        # Bookkeeping columns do not count toward "modified": nothing
        # cached shows them, so a project whose only change was a
        # pending-notification flag has nothing stale to purge.
        pending_changes = project.changes.transform_values(&:last)
        modified =
          pending_changes.keys.any? { |c| BOOKKEEPING_FIELDS.exclude?(c) }
        # Everything we write here we computed ourselves; none of it came
        # from the owner.  So write it as bookkeeping rather than with
        # save, which would bump lock_version and make an owner who has
        # the edit form open fail with "changed since you started
        # editing".  Nothing is lost by not blocking them: their save
        # recomputes these same percentages from their own answers.
        #
        # This also means no paper_trail version, which is what we want.
        # A version records who changed an entry; a recalculation is not
        # a person, and on a wide projects row each version stores a copy
        # of the old record, so a large criteria change would have
        # written thousands of them.  send_reminders already suppressed
        # versioning for the same reason.
        unless pending_changes.empty?
          write_bookkeeping_columns(project, pending_changes)
        end
      end
      # Only once with_lock has committed.  Purging while the old value
      # is still the one a reader would get invites the CDN to cache it
      # again, and nothing would come along afterward to correct it.
      next unless modified

      changed += 1
      purge_project_cdn_data(project)
    end
    Project.skip_callbacks = false
    # Say what we did.  purge_all logged nothing on success, so its
    # effect could never be confirmed from the log afterward; see
    # docs/warning_failures.md.
    Rails.logger.info(
      "Recalculation changed #{changed} projects and purged each from " \
      'the CDN.'
    )
  end

  # Purge one project's cached data from the CDN, now and again shortly
  # afterward.
  #
  # One key does for all of it: `record_key` is `projects/<id>`, and the
  # badge, baseline badge, and JSON responses all carry it as a
  # surrogate key (see set_surrogate_key_header).
  #
  # The repeat closes the race the controller documents at length around
  # its own saves. A response that was already in flight when we
  # committed can reach the CDN just after the purge and cache the old
  # badge again, where it then sits until it expires. The whole-cache
  # purge this replaces did not have that problem, because it ran at the
  # end of the recalculation, long after most projects had committed;
  # purging each project as soon as it is saved brings the race back, so
  # it has to be closed the same way.
  #
  # Both are jobs, not direct calls, so a purge that fails is retried
  # with backoff rather than swallowed, which is what `purge_all` does.
  # That retry is also why there is no "too many changed, purge
  # everything instead" fallback here. Fastly answers a rate limit with
  # an unsuccessful response, `purge_by_key` returns false, the job
  # raises and backs off, so a large recalculation purges more slowly
  # rather than losing purges. Dropping the whole cache of a site this
  # busy to avoid going slowly would be the worse trade.
  #
  # @param project [Project] project whose cached data is now stale
  # @return [void]
  def self.purge_project_cdn_data(project)
    key = project.record_key
    PurgeCdnProjectJob.perform_later(key)
    # The one source of truth for this delay lives on the controller;
    # config/puma.rb reaches for it the same way.
    PurgeCdnProjectJob
      .set(wait: ApplicationController::BADGE_PURGE_DELAY.seconds)
      .perform_later(key)
  end
  private_class_method :purge_project_cdn_data

  # Note any badge level +project+ has just lost, so the daily task can
  # notify its owner in a rate-limited batch.  We always overwrite with
  # the most recent loss; the daily task handles clearing.
  #
  # Assigns rather than writes: the caller saves.  That is safe here
  # because the record came from find_each and is fully loaded, unlike
  # the notification loop's tight SELECT.
  #
  # Resetting loss_send_attempts is the reason this is worth its own
  # method.  A project that exhausted its attempts on an earlier loss
  # would otherwise be permanently unnotifiable, and the next genuine
  # loss would be dropped without a word.  See docs/warning_failures.md.
  #
  # @param project [Project] project just recalculated, not yet saved
  # @param old_metal [String] metal level before recalculation
  # @param old_baseline [String] baseline level before recalculation
  # @return [void]
  def self.record_pending_losses(project, old_metal, old_baseline)
    ranks = Sections::BADGE_LEVEL_RANK
    metal_lost = Sections.badge_level_lost?(old_metal,
                                            project.badge_level)
    baseline_lost = Sections.badge_level_lost?(
      old_baseline, project.baseline_badge_level
    )
    return unless metal_lost || baseline_lost

    project.unreported_badge_loss = ranks[old_metal] if metal_lost
    if baseline_lost
      project.unreported_baseline_badge_loss = ranks[old_baseline]
    end
    project.loss_send_attempts = 0
  end
  private_class_method :record_pending_losses

  # Preview or record which projects will lose a badge when criteria change.
  #
  # Call this BEFORE running update_all_badge_percentages so that owners can
  # be warned in advance.  The method recalculates badge levels in memory
  # (same logic as update_all_badge_percentages) but never writes the new
  # percentages back — only the warning columns are touched.
  #
  # @param levels [Array<String>] criteria level keys to recalculate
  # @param effective_date [Date] date the criteria change takes effect
  # @param report [Boolean] when true, print a human-readable report to
  #   stdout instead of writing to the database (default: false)
  # @return [void]
  # rubocop:disable-next Metrics/MethodLength, Metrics/AbcSize
  def self.update_all_badge_warnings(levels, effective_date:, report: false)
    raise TypeError, 'levels must be an Array' unless levels.is_a?(Array)

    levels.each do |l|
      raise ArgumentError, "Invalid level: #{l}" unless l.in? Criteria.keys
    end
    # No skip_callbacks here: we never call project.save!, so the
    # before_save callback cannot fire.  update_columns bypasses callbacks
    # unconditionally, making skip_callbacks both unnecessary and risky
    # (an exception would leave it true for the process lifetime).
    Project.find_each(batch_size: BULK_RECALC_BATCH_SIZE) do |project|
      apply_badge_warning_for_project(project, levels,
                                      effective_date: effective_date,
                                      report: report)
    end
  end

  # Recalculates badge levels for one project and either prints a warning
  # report line (report: true) or writes warning columns to the DB.
  # Private helper for update_all_badge_warnings.
  # @param project [Project] the project to check
  # @param levels [Array<String>] criteria level keys to recalculate
  # @param effective_date [Date] date the criteria change takes effect
  # @param report [Boolean] print instead of writing to DB
  # @return [void]
  # rubocop:disable Metrics/MethodLength, Metrics/AbcSize
  def self.apply_badge_warning_for_project(
    project,
    levels,
    effective_date:,
    report:
  )
    old_metal_level    = project.badge_level
    old_baseline_level = project.baseline_badge_level
    current_time = Time.now.utc
    levels.each { |level| project.update_badge_percentage(level, current_time) }
    project.update_tiered_percentage
    project.update_baseline_tiered_percentage
    new_metal_level    = project.badge_level
    new_baseline_level = project.baseline_badge_level

    metal_lost    = Sections.badge_level_lost?(old_metal_level, new_metal_level)
    baseline_lost = Sections.badge_level_lost?(old_baseline_level,
                                               new_baseline_level)
    return unless metal_lost || baseline_lost

    if report
      print_warning_report_lines(project, metal_lost, baseline_lost,
                                 old_metal_level, new_metal_level,
                                 old_baseline_level, new_baseline_level)
    else
      save_warning_columns(project, effective_date, metal_lost, baseline_lost,
                           old_metal_level, old_baseline_level)
    end
  end
  private_class_method :apply_badge_warning_for_project
  # rubocop:enable Metrics/MethodLength, Metrics/AbcSize

  # Prints admin report lines for one project's pending badge warning.
  # @param project [Project] the project (full object needed for name)
  # @return [void]
  # rubocop:disable Metrics/ParameterLists
  def self.print_warning_report_lines(
    project,
    metal_lost,
    baseline_lost,
    old_metal_level,
    new_metal_level,
    old_baseline_level,
    new_baseline_level
  )
    user = User.select('id, name, email, original_email')
               .find(project.user_id)
    email = user.email_if_decryptable
    prefix = "Project #{project.id} \"#{project.name}\" | " \
             "User #{user.id} #{user.name} <#{email}>"
    # rubocop:disable Rails/Output
    if metal_lost
      $stdout.puts "#{prefix} | #{old_metal_level} -> #{new_metal_level}"
    end
    return unless baseline_lost

    $stdout.puts "#{prefix} | " \
                 "#{old_baseline_level} -> #{new_baseline_level} (baseline)"

    # rubocop:enable Rails/Output
  end
  private_class_method :print_warning_report_lines
  # rubocop:enable Metrics/ParameterLists

  # Writes warning columns to the DB for one project.
  # @return [void]
  # rubocop:disable Rails/SkipsModelValidations, Metrics/ParameterLists
  def self.save_warning_columns(
    project,
    effective_date,
    metal_lost,
    baseline_lost,
    old_metal_level,
    old_baseline_level
  )
    # Reset the attempt count: this is a new warning, and a project that
    # exhausted its attempts on an earlier one must not be left
    # permanently unwarnable.  Unconditional because the caller reaches
    # here only when a level is at risk.  See docs/warning_failures.md.
    ranks = Sections::BADGE_LEVEL_RANK
    cols = {
      badge_warning_effective_date: effective_date,
      warning_send_attempts: 0
    }
    cols[:unreported_badge_warning] = ranks[old_metal_level] if metal_lost
    if baseline_lost
      cols[:unreported_baseline_badge_warning] = ranks[old_baseline_level]
    end
    project.update_columns(cols)
  end
  private_class_method :save_warning_columns
  # rubocop:enable Rails/SkipsModelValidations, Metrics/ParameterLists

  # The following configuration options are trusted.  Set them to
  # reasonable numbers or accept the defaults.

  # Maximum number of loss-notification emails to send per day.
  # Start small until we are confident the code is correct; the pending
  # queue will drain over subsequent days even with a small cap.
  MAX_BADGE_LOSS_NOTIFICATIONS =
    (ENV['BADGEAPP_MAX_BADGE_LOSS_NOTIFICATIONS'] || 10).to_i

  # Maximum number of warning-notification emails to send per day.
  MAX_BADGE_WARNING_NOTIFICATIONS =
    (ENV['BADGEAPP_MAX_BADGE_WARNING_NOTIFICATIONS'] || 10).to_i

  # How many times to try delivering one notification before giving up.
  # At a nightly cadence this is five days to ride out an outage.  The
  # bound is what stops "retry tomorrow" becoming "retry forever": a
  # permanently rejected address would otherwise fail every night
  # indefinitely, which is this incident again with a different cause.
  MAX_NOTIFICATION_ATTEMPTS =
    (ENV['BADGEAPP_MAX_NOTIFICATION_ATTEMPTS'] || 5).to_i

  # How we tell "try again later" from "this will never work".  The
  # split lives here as an explicit list rather than in a reviewer's
  # head, because it decides whether an owner eventually hears from us.
  #
  # These constants come from net/smtp, which the mail gem loads at
  # boot.  If that ever stopped being true this file would fail to load
  # outright, which is a loud failure and the right kind.
  TRANSIENT_SEND_ERRORS = [
    Net::SMTPServerBusy, # 4xx, the server is asking us to wait
    Net::OpenTimeout, Net::ReadTimeout,
    Errno::ECONNRESET, Errno::ECONNREFUSED,
    IOError
  ].freeze

  # 5xx and friends.  These do not improve overnight, so retrying only
  # delays the report and wastes the attempt budget.
  PERMANENT_SEND_ERRORS = [
    Net::SMTPFatalError, Net::SMTPSyntaxError,
    Net::SMTPAuthenticationError
  ].freeze

  # Columns selected for the loss-notification project query.  Tight list so
  # we avoid pulling criteria status/justification data into memory.
  # tiered_percentage and badge_percentage_baseline_* are small integers
  # needed to compute the current badge level for the "now at X" email line.
  #
  # CAREFUL.  Trimming these two lists for memory is exactly how this
  # code broke: omitting lock_version made every clear silently match no
  # row.  Anything the notification path reads or writes must be listed,
  # including the *_send_attempts counters, and anything a mail template
  # comes to use, since deliver_now renders from the record as loaded.
  # Omissions raise ActiveModel::MissingAttributeError rather than
  # failing quietly, so add columns here before using them.
  LOSS_NOTIFY_PROJECT_FIELDS =
    'id, user_id, updated_at, unreported_badge_loss, ' \
    'unreported_baseline_badge_loss, loss_send_attempts, ' \
    'tiered_percentage, badge_percentage_baseline_1, ' \
    'badge_percentage_baseline_2, badge_percentage_baseline_3'

  # Columns selected for the warning-notification project query.
  # Includes badge_warning_effective_date so the email can state the deadline.
  WARN_NOTIFY_PROJECT_FIELDS =
    'id, user_id, updated_at, unreported_badge_warning, ' \
    'unreported_baseline_badge_warning, warning_send_attempts, ' \
    'badge_warning_effective_date, tiered_percentage, ' \
    'badge_percentage_baseline_1, badge_percentage_baseline_2, ' \
    'badge_percentage_baseline_3'

  # Columns selected when loading a user for loss/warning notification sending.
  # Tight list; the loop loads at most MAX_BADGE_*_NOTIFICATIONS users.
  LOSS_NOTIFY_USER_FIELDS =
    'id, important_notifications, email, original_email, ' \
    'preferred_locale'

  # Maximum number of reminders to send by email at one time.
  # We want a rate limit to avoid being misinterpreted as a spammer,
  # and also to limit damage if there's a mistake in the code.
  # By default, start very low until we're confident in the code.
  MAX_REMINDERS = (ENV['BADGEAPP_MAX_REMINDERS'] || 2).to_i

  # Minimum number of days since last lost a badge before sending reminder,
  # if it lost one.
  LOST_PASSING_REMINDER = (ENV['BADGEAPP_LOST_PASSING_REMINDER'] || 30).to_i

  # Minimum number of days since project last updated before sending reminder
  LAST_UPDATED_REMINDER = (ENV['BADGEAPP_LAST_UPDATED_REMINDER'] || 30).to_i

  # Minimum number of days since project was last sent a reminder
  LAST_SENT_REMINDER = (ENV['BADGEAPP_LAST_SENT_REMINDER'] || 60).to_i

  # Returns projects that should be reminded to work on their badges.
  # See: https://github.com/ossf/best-practices-badge/issues/487
  # Selects in-progress projects that are inactive, not recently reminded,
  # have valid email, and owner accepts emails. Uses single database query.
  # @return [ActiveRecord::Relation] projects eligible for reminders
  # rubocop:disable-next Metrics/AbcSize, Metrics/MethodLength
  def self.projects_to_remind
    # This is computed entirely using the ActiveRecord query interface
    # as a single select+sort+limit, and not implemented using methods or
    # direct SQL commands. Using the ActiveRecord query interface will turn
    # this directly into a single database request, which will be blazingly
    # fast regardless of the database size (via the indexes). Method
    # invocations would be super-slow, and direct SQL commands will be less
    # portable than ActiveRecord's interface (which works to paper over
    # differences between SQL engines).
    #
    # Select projects eligible for reminders =
    #   in_progress and not_recently_lost_badge
    #   and inactive and not_recently_reminded and valid_email
    #   and owner_accepts_emails.
    # where these terms are defined as:
    #   in_progress = badge_percentage_0 (passing) less than 100% AND
    #     badge_percentage_baseline_1 is NULL or less than 100%.
    #     A project that has completed either passing or baseline-1
    #     is not considered "in progress" for reminder purposes.
    #   not_recently_lost_badge = (lost_passing_at IS NULL OR
    #     less than LOST_PASSING_REMINDER days ago) AND
    #     (lost_baseline_1_at IS NULL OR less than
    #     LOST_PASSING_REMINDER days ago)
    #   inactive = updated_at is LAST_UPDATED_REMINDER (30) days ago or more
    #   not_recently_reminded = last_reminder_at IS NULL OR
    #     more than 60 days ago. Notice that if recently_reminded is null
    #     (no reminders have been sent), only the other criteria matter.
    #   valid_email = users.email (joined) is not null
    #   owner_accepts_emails = users.notification_emails is true
    # Prioritize. Sort by the last_reminder_at datetime
    #   (use updated_at if last_reminder_at is null), oldest first.
    #   Since last_reminder_at gets updated with a newer datetime when
    #   we send a message, each email we send will lower its reminder
    #   priority. Thus we will eventually cycle through all inactive projects
    #   if none of them respond to reminders.
    #   Use: projects.order("COALESCE(last_reminder_at, updated_at)")
    #   We cannot check if email includes "@" here, because they are
    #   encrypted (the database does not have access to the keys, by intent).
    #
    # The "reorder" below uses "Arel.sql" to work around
    # a deprecation warning from Rails 5.2, and
    # is not expected to work in Rails 6.  The warning is as follows:
    # DEPRECATION WARNING: Dangerous query method
    # (method whose arguments are used as raw SQL) called with
    # non-attribute argument(s): "COALESCE(last_reminder_at,
    # projects.updated_at)". Non-attribute arguments will be
    # disallowed in Rails 6.0. This method should not be called with
    # user-provided values, such as request parameters or model
    # attributes. Known-safe values can be passed by wrapping
    # them in Arel.sql().
    # For now we'll wrap them as required.  This is unfortunate; it would
    # dangerous if user-provided data was used, but that is not the case.
    # We're hoping Rails 6 will give us an alternative construct.
    # If not, alternatives include creating a calculated field
    # (e.g., one that does the coalescing).
    Project
      .select('projects.*, users.email as user_encrypted_email')
      .where(
        'badge_percentage_0 < 100 AND ' \
        '(badge_percentage_baseline_1 IS NULL OR ' \
        'badge_percentage_baseline_1 < 100)'
      )
      .where(
        '(lost_passing_at IS NULL OR lost_passing_at < ?) AND ' \
        '(lost_baseline_1_at IS NULL OR lost_baseline_1_at < ?)',
        LOST_PASSING_REMINDER.days.ago, LOST_PASSING_REMINDER.days.ago
      )
      .where(projects: { updated_at: ...LAST_UPDATED_REMINDER.days.ago })
      .where('last_reminder_at IS NULL OR last_reminder_at < ?',
             LAST_SENT_REMINDER.days.ago)
      .joins(:user).references(:user) # Need this to check email address
      .where('user_id IS NOT NULL') # Safety check
      .where('users.email IS NOT NULL')
      .where(users: { notification_emails: true })
      .reorder(Arel.sql('COALESCE(last_reminder_at, projects.updated_at)'))
      .first(MAX_REMINDERS)
  end

  # Returns projects with a pending badge-loss notification (either series).
  # Selects only the columns needed for notification — no criteria data.
  # Ordered by updated_at DESC so recently-active projects are notified first.
  # @return [ActiveRecord::Relation]
  def self.projects_with_pending_loss_notifications
    Project
      .select(LOSS_NOTIFY_PROJECT_FIELDS)
      .where('unreported_badge_loss > 0 OR unreported_baseline_badge_loss > 0')
      .reorder('updated_at DESC')
  end
  private_class_method :projects_with_pending_loss_notifications

  # Write bookkeeping columns for one project: clearing a pending
  # notification flag, stamping a delivery, counting a failed attempt,
  # recording when we last sent a reminder, storing a recalculated
  # percentage, or any combination the caller names.
  #
  # Use this for anything that is *our* record of what the application
  # did, as opposed to what the project's owner told us.  Owner content
  # must go through a normal save, so that optimistic locking can catch
  # two people editing the same entry.  Bookkeeping must not, because
  # bumping lock_version tells an owner in mid-edit that their entry
  # "changed since you started editing" when nothing of theirs did.
  #
  # This issues plain parameterized SQL rather than going through the ORM,
  # deliberately.  Both ORM paths carry hidden behavior that has already
  # broken this exact code once each:
  #
  #   update_columns adds lock_version to the WHERE clause, so a record
  #   loaded through a tight SELECT that omits that column sends
  #   "AND lock_version = 0", matches no row for any project that has ever
  #   been edited, and returns false without raising.  That is the defect
  #   that re-sent the same emails nightly for five weeks.
  #
  #   update_all adds "lock_version = lock_version + 1" to the SET clause,
  #   which would make a project owner's in-flight edit fail with
  #   StaleObjectError, telling them their entry "changed since you started
  #   editing" when only our bookkeeping columns had moved.
  #
  # A literal UPDATE touches exactly the columns named, leaves lock_version
  # alone by never mentioning it, ignores default_scope, and stays correct
  # across ORM upgrades.  See docs/warning_failures.md.
  #
  # SECURITY: values are bound parameters.  Column names are interpolated,
  # so they are first checked against the real schema; callers pass literal
  # symbols, never user input.
  #
  # Going around the ORM also means going around its type serialization,
  # so values are quoted as the database adapter sees them.  That is
  # correct for every column `projects` has, since they are all plain
  # scalars: boolean, date, datetime, integer, string, and text.  If
  # someone ever adds a jsonb, array, or custom-typed column, do not
  # write it through here without checking that it round-trips.
  #
  # @param project [Project] project whose bookkeeping should be written
  # @param columns [Hash] columns and values to write
  # @return [Boolean] true if exactly one row was updated
  # @raise [ArgumentError] if asked to write something that is not a column
  # This is a command that reports whether it succeeded, not a predicate;
  # a trailing "?" would wrongly suggest it has no side effects.
  # rubocop:disable-next Naming/PredicateMethod
  def self.write_bookkeeping_columns(project, columns)
    rows_updated = update_one_project(project.id, columns)
    return true if rows_updated == 1

    report_failed_bookkeeping_write(project, columns, rows_updated)
    false
  end

  # Set the given columns on exactly one project, by parameterized SQL.
  # See write_bookkeeping_columns for why this does not use the ORM.
  # @param id [Integer] project id
  # @param columns [Hash] columns and values to write
  # @return [Integer] number of rows updated
  # @raise [ArgumentError] if asked to write something that is not a column
  def self.update_one_project(id, columns)
    unknown = columns.keys.map(&:to_s) - column_names
    raise ArgumentError, "Not projects columns: #{unknown}" if unknown.any?

    assignments = columns.keys.map { |column| "#{column} = ?" }.join(', ')
    sql = sanitize_sql_array(
      [
        "UPDATE projects SET #{assignments} WHERE id = ?",
        *columns.values, id
      ]
    )
    with_connection { |conn| conn.update(sql) }
  end
  private_class_method :update_one_project

  # Report a bookkeeping write that did not affect exactly one row.
  # Silence here is precisely what let duplicate emails go out nightly for
  # five weeks, so this must be noisy even though it cannot be recovered
  # from automatically.
  # @param project [Project] the project we failed to update
  # @param columns [Hash] the columns we tried to write
  # @param rows_updated [Integer] how many rows actually changed
  # @return [void]
  def self.report_failed_bookkeeping_write(project, columns, rows_updated)
    message =
      "Bookkeeping write affected #{rows_updated} rows (expected 1) " \
      "for project #{project.id}, columns #{columns.keys.join(', ')}. " \
      'Whatever this recorded did not get recorded, so a task that ' \
      'depends on it may repeat work it has already done.'
    Rails.logger.error(message)
    # No-op unless Sentry is configured (SENTRY_DSN set).
    Sentry.capture_message(message)
  end
  private_class_method :report_failed_bookkeeping_write

  # Everything that differs between the four notification kinds: two
  # series, loss and warning, each with a metal kind and a baseline kind.
  # send_notifications below is driven entirely by these entries, so
  # adding a kind is a data change rather than another copy of the loop.
  # :flag names the column holding the rank of the level involved,
  # :levels turns that rank back into a level name, and :suffix picks the
  # badge series for the email.  Kinds are listed in the order they send.
  NOTIFICATION_SERIES = {
    loss: {
      sent_at: :last_loss_sent_at,
      attempts: :loss_send_attempts,
      kinds: [
        {
          flag: :unreported_badge_loss,
          levels: BADGE_LEVELS, suffix: 'badge'
        },
        {
          flag: :unreported_baseline_badge_loss,
          levels: BASELINE_BADGE_LEVELS, suffix: 'baseline'
        }
      ]
    },
    warning: {
      sent_at: :last_warning_sent_at,
      attempts: :warning_send_attempts,
      kinds: [
        {
          flag: :unreported_badge_warning,
          levels: BADGE_LEVELS, suffix: 'badge'
        },
        {
          flag: :unreported_baseline_badge_warning,
          levels: BASELINE_BADGE_LEVELS, suffix: 'baseline'
        }
      ]
    }
  }.freeze

  # What one notification attempt did.  This is the vocabulary the block
  # given to send_notifications answers in.
  #
  #   :sent               mail was delivered
  #   :not_relevant       the notification no longer means anything, so
  #                       there is nothing to send and nothing to keep
  #   :suppressed         we chose not to send: the owner has opted out
  #                       of important notifications, or has no usable
  #                       address
  #   :transient_failure  delivery failed in a way that may work later
  #   :permanent_failure  delivery failed in a way that will not
  #
  # The old Boolean could express none of this: everything but "sent"
  # was "false", and treating those cases alike is what discarded a
  # suppressed owner's notification permanently.  Each now gets the
  # handling it deserves in record_outcome.  See
  # docs/warning_failures.md.
  NOTIFICATION_OUTCOMES = %i[
    sent not_relevant suppressed transient_failure permanent_failure
  ].freeze

  # Confirm that a notification block answered in the agreed vocabulary.
  # A block still returning the old +true+ would otherwise be read as
  # "not sent", quietly undercounting mail and, once the outcomes drive
  # clearing, quietly mishandling the flag.  Fail loudly instead.
  # @param outcome [Symbol] what the block returned
  # @return [Symbol] the same outcome, if it is a known one
  # @raise [ArgumentError] if the outcome is not in NOTIFICATION_OUTCOMES
  def self.checked_outcome(outcome)
    return outcome if NOTIFICATION_OUTCOMES.include?(outcome)

    raise ArgumentError, "Unknown notification outcome: #{outcome.inspect}"
  end
  private_class_method :checked_outcome

  # Try to deliver one notification, turning a delivery failure into an
  # outcome instead of letting it end the run.  Only the send itself is
  # rescued: checked_outcome runs outside, so a block answering outside
  # the vocabulary still fails loudly rather than being mistaken for a
  # transient network problem.
  #
  # @param project [Project] project to notify about
  # @param user [User] the project owner, already loaded
  # @param kind [Hash] one entry of a series' :kinds
  # @param rank [Integer] rank of the level this notification concerns
  # @return [Symbol] one of NOTIFICATION_OUTCOMES
  def self.attempt_notification(project, user, kind, rank)
    result =
      begin
        yield(project, user, kind[:levels][rank], kind[:suffix])
      rescue StandardError => e
        classify_send_error(e, project, kind)
      end
    checked_outcome(result)
  end
  private_class_method :attempt_notification

  # Decide whether a delivery failure is worth trying again.
  # @param error [StandardError] what the delivery raised
  # @param project [Project] project we were notifying about
  # @param kind [Hash] one entry of a series' :kinds
  # @return [Symbol] :transient_failure or :permanent_failure
  def self.classify_send_error(error, project, kind)
    Rails.logger.error(
      "Notification #{kind[:flag]} for project #{project.id} failed: " \
      "#{error.class}: #{error.message}"
    )
    return :permanent_failure if error_matches?(PERMANENT_SEND_ERRORS, error)
    return :transient_failure if error_matches?(TRANSIENT_SEND_ERRORS, error)

    # We could not classify it, which is a gap in those two lists and
    # deserves attention now rather than in five nights' time.  Treat it
    # as transient anyway: the attempt bound caps the cost of guessing
    # wrong in that direction, while guessing "permanent" would drop the
    # notification silently, with no bound and no signal.
    Sentry.capture_exception(error)
    :transient_failure
  end
  private_class_method :classify_send_error

  # @param classes [Array<Class>] exception classes to test against
  # @param error [StandardError] the error to classify
  # @return [Boolean] true if +error+ is one of +classes+
  def self.error_matches?(classes, error)
    classes.any? { |klass| error.is_a?(klass) }
  end
  private_class_method :error_matches?

  # Record what one notification attempt did.
  #
  #   :sent               clear the flag and stamp the delivery time
  #   :not_relevant       clear the flag; nothing was delivered, so
  #                       nothing is stamped
  #   :suppressed         leave it pending, for a run when we can send
  #   :transient_failure  count the attempt; give up once they run out
  #   :permanent_failure  give up now, it will not improve tomorrow
  #
  # Only :sent writes the sent-at column.  Those columns are the record
  # of delivery now that mail goes out synchronously, so stamping them
  # when nothing was delivered would recreate the misleading state that
  # made this incident so hard to diagnose.
  #
  # @param project [Project] project we were notifying about
  # @param kind [Hash] one entry of a series' :kinds
  # @param series [Hash] one entry of NOTIFICATION_SERIES
  # @param outcome [Symbol] one of NOTIFICATION_OUTCOMES
  # @param now [Time] time to record as the delivery time
  # @return [Boolean] true if this notification is still pending, which
  #   report_stuck_queue needs so that a deliberate deferral is not
  #   mistaken for a queue that has stopped draining
  def self.record_outcome(project, kind, series, outcome, now)
    case outcome
    when :sent, :not_relevant
      columns = { kind[:flag] => 0 }
      columns[series[:sent_at]] = now if outcome == :sent
      write_bookkeeping_columns(project, columns)
      false
    when :transient_failure, :permanent_failure
      handle_send_failure(project, kind, series, outcome)
    else
      # :suppressed writes nothing at all, deliberately.  Clearing here
      # would mean an owner who re-enables notifications gets nothing,
      # since no new flag is raised unless the badge changes level
      # again.  It stays pending, on purpose.
      true
    end
  end
  private_class_method :record_outcome

  # A delivery failed.  Count the attempt, and stop trying once the
  # count runs out, so that "retry tomorrow" cannot quietly become
  # "retry forever" and recreate this incident with a different cause.
  # @param project [Project] project we were notifying about
  # @param kind [Hash] one entry of a series' :kinds
  # @param series [Hash] one entry of NOTIFICATION_SERIES
  # @param outcome [Symbol] :transient_failure or :permanent_failure
  # @return [Boolean] true if the notification is still pending
  # Writes to the database, so it is a command that answers a question,
  # not a predicate; a trailing "?" would suggest it has no effect.
  # rubocop:disable-next Naming/PredicateMethod
  def self.handle_send_failure(project, kind, series, outcome)
    attempts = project[series[:attempts]] + 1
    if outcome == :transient_failure &&
       attempts < MAX_NOTIFICATION_ATTEMPTS
      # Leave the flag set so that a later run tries again.
      write_bookkeeping_columns(project, series[:attempts] => attempts)
      true
    else
      abandon_notification(project, kind, series, outcome, attempts)
      false
    end
  end
  private_class_method :handle_send_failure

  # Give up on a notification.  Clear the flag so it stops being
  # retried, keep the attempt count as the record of why it stopped, and
  # say so loudly: the owner will not hear this message, which is the
  # price of not mailing the same person forever, and that price must
  # not be paid in silence.
  # @param project [Project] project we were notifying about
  # @param kind [Hash] one entry of a series' :kinds
  # @param series [Hash] one entry of NOTIFICATION_SERIES
  # @param outcome [Symbol] why we are giving up
  # @param attempts [Integer] attempts made, recorded as the reason
  # @return [void]
  def self.abandon_notification(project, kind, series, outcome, attempts)
    message =
      "Abandoning #{kind[:flag]} notification for project " \
      "#{project.id} after #{attempts} attempt(s): #{outcome}."
    Rails.logger.error(message)
    # No-op unless Sentry is configured (SENTRY_DSN set).
    Sentry.capture_message(message)
    write_bookkeeping_columns(
      project, kind[:flag] => 0, series[:attempts] => attempts
    )
  end
  private_class_method :abandon_notification

  # Check, after a run that examined everything, that the queue actually
  # drained.
  #
  # This re-reads the database rather than trusting what the writes above
  # reported, which is the whole point of it.  The defect this repair
  # exists for reported eleven emails sent and eleven flags cleared, and
  # left eleven flags set; every layer said it had worked.  An
  # end-to-end count is the one check that does not take their word for
  # it.
  #
  # +expected+ is the number of projects we deliberately left pending:
  # owners we cannot mail, and notifications waiting on a retry. Without
  # that subtraction this would cry wolf every night, and a nightly
  # false alarm is exactly the habit that let the original defect run
  # for five weeks.
  #
  # @param pending [ActiveRecord::Relation] the pending-notification scope
  # @param expected [Integer] projects deliberately left pending
  # @return [void]
  def self.report_stuck_queue(pending, expected)
    # reselect: the caller's tight column list would become a syntax
    # error inside COUNT().
    remaining = pending.reselect('projects.id').count
    return if remaining <= expected

    message =
      "Notification queue did not drain: #{remaining} projects still " \
      'pending after a run that finished under its cap, of which ' \
      "#{expected} were deliberately deferred. Flags may not be " \
      'clearing; see docs/warning_failures.md.'
    Rails.logger.error(message)
    # No-op unless Sentry is configured (SENTRY_DSN set).
    Sentry.capture_message(message)
  end
  private_class_method :report_stuck_queue

  # Send one series of notification emails in a rate-limited batch.
  # Only mail actually sent counts toward +cap+; notifications drained
  # without sending do not.  Stops as soon as the cap is hit.  What each
  # outcome does to the pending flag is in record_outcome.
  #
  # Mail is delivered synchronously (deliver_now), as
  # ProjectsController.send_reminders already does at a larger volume, so
  # that the outcome of delivery is known here.  With deliver_later the
  # loop learned only that a job had been enqueued, which is why
  # last_loss_sent_at and last_warning_sent_at could not honestly claim to
  # record deliveries.  The cost is that SMTP latency now sits in the
  # nightly task, bounded by +cap+.
  #
  # @param pending [ActiveRecord::Relation] projects with a pending flag
  # @param cap [Integer] most emails to send in this run
  # @param series [Hash] one entry of NOTIFICATION_SERIES
  # @yieldparam project [Project] project to notify about
  # @yieldparam user [User] the project owner, already loaded
  # @yieldparam old_level [String] level the notification concerns
  # @yieldparam badge_suffix [String] 'badge' or 'baseline'
  # @yieldreturn [Symbol] one of NOTIFICATION_OUTCOMES
  # @return [Integer] number of emails sent
  def self.send_notifications(pending, cap, series, &block)
    emails_sent = 0
    deferred = 0
    pending.each do |project|
      break if emails_sent >= cap

      sent, still_pending =
        notify_project(project, series, cap - emails_sent, &block)
      emails_sent += sent
      deferred += 1 if still_pending
    end
    # Reaching the cap leaves work behind legitimately and means we did
    # not look at the rest, so there is nothing to conclude.  A run that
    # examined everything and still landed exactly on the cap skips the
    # check too; that costs one night's alarm at worst, and is far
    # cheaper than a flag tracking which of two breaks we took.
    report_stuck_queue(pending, deferred) if emails_sent < cap
    emails_sent
  end
  private_class_method :send_notifications

  # Send whatever +project+ has pending in this series, up to +allowed+
  # more emails.
  #
  # @param project [Project] project to notify about
  # @param series [Hash] one entry of NOTIFICATION_SERIES
  # @param allowed [Integer] emails this project may still send
  # @yieldparam project [Project] project to notify about
  # @yieldparam user [User] the project owner, already loaded
  # @yieldparam old_level [String] level the notification concerns
  # @yieldparam badge_suffix [String] 'badge' or 'baseline'
  # @yieldreturn [Symbol] one of NOTIFICATION_OUTCOMES
  # @return [Array(Integer, Boolean)] emails sent, and whether anything
  #   is still pending for this project afterward
  # rubocop:disable-next Metrics/MethodLength, Metrics/AbcSize
  def self.notify_project(project, series, allowed, &block)
    # Tight SELECT: only the fields needed for sending or skipping.
    # Bounded by the cap, so N+1 cost is minimal.
    user = User.select(LOSS_NOTIFY_USER_FIELDS).find(project.user_id)
    # deliverable_email? is the mailers' own test, so what we count as
    # sent and what they will actually send cannot drift apart.
    can_email = user.important_notifications? && user.deliverable_email?
    now = Time.now.utc
    sent = 0
    still_pending = false
    series[:kinds].each do |kind|
      break if sent >= allowed

      rank = project[kind[:flag]]
      next if rank <= 0

      outcome =
        if can_email
          attempt_notification(project, user, kind, rank, &block)
        else
          :suppressed
        end
      sent += 1 if outcome == :sent
      # Record every series even when an earlier notification remains pending.
      still_pending = record_outcome(project, kind, series, outcome, now) || still_pending
    end
    [sent, still_pending]
  end
  private_class_method :notify_project

  # Send badge-loss notification emails in a rate-limited daily batch.
  # @return [Integer] number of emails sent
  def self.send_loss_notifications
    send_notifications(
      projects_with_pending_loss_notifications,
      MAX_BADGE_LOSS_NOTIFICATIONS, NOTIFICATION_SERIES[:loss]
    ) do |project, user, level, suffix|
      send_loss_email(project, user, level, suffix)
    end
  end

  # Deliver one loss-notification email if the loss is still current.
  # Skips silently if the project has since regained the lost level.
  # @param project [Project] the project whose badge was lost
  # @param user [User] the project owner (pre-fetched, avoids N+1)
  # @param old_level [String] the badge level that was lost
  # @param badge_suffix [String] 'badge' or 'baseline'
  # @return [Symbol] :sent, or :not_relevant if the level was regained
  def self.send_loss_email(project, user, old_level, badge_suffix)
    new_level =
      if badge_suffix == 'baseline'
        project.baseline_badge_level
      else
        project.badge_level
      end
    # The level is back, so there is no loss left to report.
    return :not_relevant unless Sections.badge_level_lost?(old_level, new_level)

    ReportMailer.email_owner_with_user(
      project, user, old_level, new_level, true, badge_suffix
    ).deliver_now!
    :sent
  end
  private_class_method :send_loss_email

  # Returns projects with a pending badge-warning notification (either series).
  # Selects only the columns needed for notification — no criteria data.
  # Ordered by updated_at DESC so recently-active projects are warned first.
  # @return [ActiveRecord::Relation]
  def self.projects_with_pending_warning_notifications
    Project
      .select(WARN_NOTIFY_PROJECT_FIELDS)
      .where('unreported_badge_warning > 0 OR ' \
             'unreported_baseline_badge_warning > 0')
      .reorder('updated_at DESC')
  end
  private_class_method :projects_with_pending_warning_notifications

  # Send badge-warning notification emails in a rate-limited daily batch.
  # @return [Integer] number of emails sent
  def self.send_warning_notifications
    send_notifications(
      projects_with_pending_warning_notifications,
      MAX_BADGE_WARNING_NOTIFICATIONS, NOTIFICATION_SERIES[:warning]
    ) do |project, user, level, suffix|
      send_warning_email(project, user, level, suffix)
    end
  end

  # Deliver one warning-notification email.
  #
  # A warning states a deadline, so it stops meaning anything once that
  # deadline is behind us: the badge has by then been lost or kept, and
  # either way the message would announce a date in the past.  This is
  # what the 11 stale flags of 2026-07-31 would have done had they not
  # been cleared by hand; see docs/warning_failures.md.
  #
  # A project with no recorded date is warned rather than skipped.  We
  # cannot show a deadline has passed when we do not know what it was,
  # and skipping would discard the notification for good and say
  # nothing.  save_warning_columns always records a date, so a missing
  # one is a data fault, and a fault in our bookkeeping is a poor reason
  # to leave an owner unwarned about their badge.  The template answers
  # with warned_level_message_no_date, which warns without naming a day,
  # so the owner gets a true message rather than one with a hole in it.
  #
  # @param project [Project] the project at risk of losing its badge
  # @param user [User] the project owner (pre-fetched, avoids N+1)
  # @param old_level [String] the badge level that will be lost
  # @param badge_suffix [String] 'badge' or 'baseline'
  # @return [Symbol] :sent, or :not_relevant if the deadline has passed
  def self.send_warning_email(project, user, old_level, badge_suffix)
    deadline = project.badge_warning_effective_date
    return :not_relevant if deadline && deadline < Time.zone.today

    ReportMailer.warn_owner_with_user(project, user, old_level,
                                      badge_suffix).deliver_now
    :sent
  end
  private_class_method :send_warning_email

  # Returns projects that first achieved +level+ during +target_month+.
  # @param level [Integer] badge level number (0=passing, 1=silver, 2=gold)
  # @param target_month [Date] any date within the target calendar month
  # @return [ActiveRecord::Relation, nil] projects ordered by achievement date,
  #   or nil if level is not a valid LEVEL_ID_NUMBER
  def self.projects_first_in(level, target_month)
    # Defense-in-depth: ensure 'level' is a valid value.
    return unless LEVEL_ID_NUMBERS.member?(level)

    name = COMPLETED_BADGE_LEVELS[level] # level name, e.g. 'passing'
    # We could omit listing projects which have lost & regained their
    # badge by adding this line:
    # .where('lost_#{name}_at IS NULL')
    # However, it seems reasonable to note projects that have lost their
    # badge but have since regained it (especially since it could have
    # happened within this month!). After all, we want to encourage
    # projects that have lost their badge levels to regain them.
    Project
      .select("id, name, achieved_#{name}_at")
      .where("badge_percentage_#{level} >= 100")
      .where("achieved_#{name}_at >= ?", target_month.at_beginning_of_month)
      .where("achieved_#{name}_at <= ?", target_month.at_end_of_month)
      .reorder("achieved_#{name}_at")
  end

  # Returns projects that received a reminder within the past 14 days.
  # Joins users so the caller can access the encrypted email without an N+1.
  # @return [ActiveRecord::Relation] projects with last_reminder_at set
  #   in the past 14 days, ordered by reminder date ascending
  def self.recently_reminded
    Project
      .select('projects.*, users.email as user_encrypted_email')
      .joins(:user).references(:user) # Need this to check email address
      .where('last_reminder_at IS NOT NULL')
      .where(last_reminder_at: 14.days.ago..)
      .reorder('last_reminder_at')
  end

  # Purges data about this project from the CDN if any exists.
  # @return [void]
  def purge_cdn_project
    cdn_badge_key = record_key
    FastlyRails.purge_by_key cdn_badge_key
  end

  WHAT_IS_ENOUGH = %i[criterion_passing criterion_barely].freeze

  # Grace period (in days) for broken links. A criterion is marked failing
  # only when a check finds the link still broken at least this many days
  # after detection. Checks are not guaranteed to run daily: the period is
  # measured between checks, and any check that finds the link reachable
  # resets it (see recover_link_if_flagged).
  BROKEN_LINK_GRACE_DAYS =
    (ENV['BADGEAPP_BROKEN_LINK_GRACE_DAYS'] || 14).to_i

  # Maximum number of projects to check for broken links in a single batch run.
  MAX_LINK_CHECKS = (ENV['BADGEAPP_MAX_LINK_CHECKS'] || 50).to_i

  LINK_CHECK_MAX_DURATION = 30

  # Bounds for the synchronous link check that runs after a form save.
  # Saves must stay fast, so each request gets a short timeout and the
  # whole check is bounded; the background batch does the thorough pass.
  LINK_CHECK_SAVE_TIMEOUT = 3
  LINK_CHECK_SAVE_MAX_DURATION = 10

  # Criteria that summarize other criteria; their results follow from the
  # individual criteria, so link checking skips them.
  PREREQUISITE_CRITERIA = %i[achieve_passing achieve_silver].freeze

  # Maximum number of broken-link warning emails to send in one batch run.
  MAX_BROKEN_LINK_NOTIFICATIONS =
    (ENV['BADGEAPP_MAX_BROKEN_LINK_NOTIFICATIONS'] || 10).to_i

  BROKEN_LINK_NOTIFICATION_BATCH_SIZE = 100
  BROKEN_LINK_NOTIFICATION_MAX_DURATION = 10

  BROKEN_LINK_NOTIFICATION_PROJECT_FIELDS =
    'id, user_id, name, pending_broken_link_notifications, ' \
    'broken_link_notification_send_attempts'

  BROKEN_LINK_NOTIFICATION_KIND = {
    flag: :pending_broken_link_notifications
  }.freeze

  # Return a hash mapping field/criterion symbol to an array of broken URLs
  # found in homepage_url, repo_url, and all criterion justifications.
  # rubocop:disable-next Metrics/MethodLength, Metrics/AbcSize
  def broken_links(checker = LinkChecker.new)
    broken = {}
    if homepage_url.present? && checker.url_status(homepage_url) == :broken
      broken[:homepage_url] = [homepage_url]
    end
    if repo_url.present? && checker.url_status(repo_url) == :broken
      broken[:repo_url] = [repo_url]
    end
    Criteria.all.each do |criterion_name|
      next if PREREQUISITE_CRITERIA.include?(criterion_name)

      justification = self[criterion_name.justification]
      urls = LinkChecker.extract_urls_including_flagged(justification)
      bad_urls = urls.select { |url| checker.url_status(url) == :broken }
      broken[criterion_name] = bad_urls if bad_urls.present?
    end
    broken
  end

  # Check all links on this project, applying a grace period before marking
  # criteria as failing, and notifying the owner when links break or expire.
  # @param scope [Set<Symbol>, nil] restrict checking to these units (the
  #   :homepage_url field, or criterion names); nil checks everything
  # rubocop:disable-next Metrics/MethodLength, Metrics/AbcSize
  def check_and_handle_broken_links!(
    checker: LinkChecker.new,
    grace_days: BROKEN_LINK_GRACE_DAYS,
    current_time: Time.now.utc,
    scope: nil
  )
    state = new_link_check_state
    check_base_links_with_grace(checker, grace_days, current_time, state, scope)
    check_criteria_links_with_grace(checker, grace_days, current_time, state, scope)
    persist_broken_link_changes!(state, grace_days, current_time)
    state
  end

  # Map fields whose values a save changed to the link-check units (the
  # homepage URL field, or a criterion name) whose results the change
  # could affect. Saving a project *DOES NOT* re-verify every URL
  # worldwide; ONLY the fields the user edited carry new information.
  # We do this to limit the number of URLs to check, so that it doesn't
  # take too long before the save fully completes and the user can
  # do something else.
  #
  # Callers must pass fields whose values actually changed (e.g.,
  # Project#saved_changes keys), not every field the form submitted:
  # the edit form submits every field on every save, so passing request
  # keys would re-check every URL each time.
  # @param changed_fields [Array<Symbol>, nil] fields whose values save changed
  # @return [Set<Symbol>] units to re-check; empty when no URL changed
  def self.link_check_units_for(changed_fields)
    return Set.new if changed_fields.blank?

    units = changed_fields.flat_map { |field| units_for_changed_field(field) }
    # Prerequisite criteria summarize other criteria and are never
    # link-checked (see check_criteria_links_with_grace).
    units.to_set - PREREQUISITE_CRITERIA.to_set
  end

  # Link-check units (a base URL field, or a criterion name) that one
  # changed field can affect.
  def self.units_for_changed_field(field)
    case field.to_s
    when 'homepage_url'
      # The sites_https criterion checks the homepage URL as well.
      %i[homepage_url sites_https]
    when 'repo_url'
      # repo_url is checked through the repo_public criterion.
      %i[repo_public]
    else
      criterion = criterion_names_by_justification[field.to_sym]
      criterion ? [criterion] : []
    end
  end

  # Criterion names keyed by their justification field, e.g.
  # :contribution_justification => :contribution. Criteria are static
  # after boot, so the map is computed once.
  # Criteria.all returns criterion name symbols; SymbolRefinements (used
  # above this file) provides #justification, e.g. :contribution =>
  # :contribution_justification.
  def self.criterion_names_by_justification
    @criterion_names_by_justification ||= Criteria.all.index_by(&:justification)
  end
  private_class_method :units_for_changed_field, :criterion_names_by_justification

  # Check only the links affected by fields the user just edited, and
  # annotate the results. Call this AFTER the user's edits are saved: a
  # slow or failed check must never be able to lose them, and the
  # background batch re-checks everything periodically.
  # @param changed_fields [Array<Symbol>] fields whose values the save changed
  # @param checker [LinkChecker, nil] injectable for testing
  # @return [Hash] state hash with :newly_detected, :expired, :recovered
  # rubocop:disable-next Metrics/MethodLength
  def check_links_after_save!(changed_fields, checker: nil)
    scope = self.class.link_check_units_for(changed_fields)
    state = new_link_check_state
    return state if scope.empty?

    checker ||= LinkChecker.new(
      retries: 0,
      timeout: LINK_CHECK_SAVE_TIMEOUT,
      max_total_duration: LINK_CHECK_SAVE_MAX_DURATION,
      cache: LinkChecker.shared_status_cache(urls_for_link_check(scope))
    )
    current_time = Time.now.utc
    check_base_links_with_grace(
      checker, BROKEN_LINK_GRACE_DAYS, current_time, state, scope
    )
    check_criteria_links_with_grace(
      checker, BROKEN_LINK_GRACE_DAYS, current_time, state, scope
    )
    # Do not stamp last_link_check_at when nothing changed: that column
    # orders the background batch, which checks the whole project, and a
    # scoped check that found nothing should not make us look freshly
    # checked to it.
    return state if state[:newly_detected].empty? && state[:expired].empty? &&
                    state[:recovered].empty?

    persist_broken_link_changes!(state, BROKEN_LINK_GRACE_DAYS, current_time)
    state
  end

  # Queue a form-detected warning for the regular retryable notification worker.
  # @param broken_links [Hash] criterion or URL field names mapped to broken URLs
  # @param grace_days [Integer] length of the owner-facing grace period
  # @return [Boolean, nil] whether the bookkeeping was written, or nil if empty
  def queue_new_broken_link_notification(
    broken_links, grace_days: BROKEN_LINK_GRACE_DAYS
  )
    return if broken_links.blank?

    self.class.transaction do
      reload_broken_link_notification_fields
      queue_broken_link_notifications({ newly_detected: broken_links }, grace_days)
      self.class.write_bookkeeping_columns(
        self,
        pending_broken_link_notifications: pending_broken_link_notifications,
        broken_link_notification_send_attempts: broken_link_notification_send_attempts
      )
    end
  end

  # Periodically check links across projects and notify owners / admins.
  # rubocop:disable-next Metrics/MethodLength, Metrics/AbcSize
  def self.check_projects_links(
    limit: MAX_LINK_CHECKS,
    grace_days: BROKEN_LINK_GRACE_DAYS,
    checker: nil
  )
    affected = []
    link_cache = {}
    projects = Project.reorder(
      Arel.sql(
        'last_link_check_at ASC NULLS FIRST, tiered_percentage DESC, ' \
        'updated_at ASC, id ASC'
      )
    ).limit(limit)
    projects.each do |project|
      link_cache.delete_if { |_url, status| status == :skipped }
      project_checker =
        checker || LinkChecker.new(
          max_total_duration: LINK_CHECK_MAX_DURATION, cache: link_cache
        )
      result = project.check_and_handle_broken_links!(
        checker: project_checker, grace_days: grace_days
      )
      next if result[:newly_detected].empty? && result[:expired].empty?

      affected << { project: project, result: result }
    end
    ReportMailer.report_broken_links_summary(affected).deliver_now if affected.any?
    affected.map { |entry| entry[:project].id }
  end

  def justification_exceeds_max_length?(just_key)
    val = self[just_key]
    val && !CriterionFieldValidator.justification_within_max_length?(val)
  end

  private

  # Clear the cached unfiltered index count (see INDEX_COUNT_CACHE_KEY).
  # Triggered by after_commit on create/destroy.
  def bust_index_count_cache
    Rails.cache.delete(INDEX_COUNT_CACHE_KEY)
  end

  # Normalize blank entry_locale to 'en' (the expected default)
  # HTML forms submit empty string ("") for blank selects. We normalize
  # this to 'en' to match the database default and satisfy NOT NULL constraint.
  # IMPORTANT: Only normalize if the attribute was actually loaded or assigned.
  # Due to selective field loading, the attribute might not be present at all.
  def normalize_entry_locale
    # Only normalize if attribute is present (was loaded or explicitly set)
    # has_attribute? returns false if field wasn't in SELECT query
    return unless has_attribute?(:entry_locale)

    self.entry_locale = 'en' if entry_locale.blank?
  end

  # def all_active_criteria_passing?
  #   Criteria.active.all? { |criterion| enough? criterion }
  # end

  # Checks if criterion result is sufficient (passing or barely passing).
  # This method is mirrored in assets/project-form.js as isEnough.
  # If you change this method, change isEnough accordingly.
  # @param criterion [Criteria] the criterion to check
  # @return [Boolean] true if criterion is sufficient
  def enough?(criterion)
    result = get_criterion_result(criterion)
    WHAT_IS_ENOUGH.include?(result)
  end

  # Returns HSL color value based on completion percentage.
  # This method is mirrored in assets/project-form.js as getColor.
  # If you change this method, change getColor accordingly.
  # @param value [Float] completion percentage (0.0 to 1.0)
  # @return [String] HSL color string
  def get_color(value)
    hue = (value * 120).round
    "hsl(#{hue}, 100%, 50%)"
  end

  # This method is mirrored in assets/project-form.js as getMetResult
  # If you change this method, change getMetResult accordingly.
  def get_met_result(criterion, justification)
    return :criterion_url_required if
      (criterion.met_url_required? && !contains_url?(justification)) ||
      broken_link_comment?(justification)
    return :criterion_justification_required if
      criterion.met_justification_required? &&
      !justification_good?(justification)

    :criterion_passing
  end

  # This method is mirrored in assets/project-form.js as getNAResult
  # If you change this method, change getNAResult accordingly.
  def get_na_result(criterion, justification)
    return :criterion_url_required if broken_link_comment?(justification)
    return :criterion_justification_required if
      criterion.na_justification_required? &&
      !justification_good?(justification)

    :criterion_passing
  end

  # Match against the same regex LinkChecker uses to write the marker, so
  # this stays in sync if the format changes.
  def broken_link_comment?(justification)
    return false if justification.blank?

    LinkChecker::BROKEN_LINK_PREFIX_REGEX.match?(justification)
  end

  def check_base_links_with_grace(checker, grace_days, current_time, state, scope = nil)
    return if scope && !scope.include?(:homepage_url)
    return if homepage_url.blank?

    handle_single_link_check(
      checker, :homepage_url, [homepage_url],
      %i[homepage_url_status], :homepage_url_justification,
      'Unmet', grace_days, current_time, state
    )
  end

  # rubocop:disable-next Metrics/MethodLength, Metrics/AbcSize
  def check_criteria_links_with_grace(checker, grace_days, current_time, state, scope = nil)
    seen = Set.new
    Criteria.each_value do |level_criteria|
      level_criteria.each_value do |criterion|
        name = criterion.name
        next if PREREQUISITE_CRITERIA.include?(name) || seen.include?(name)
        next if scope && !scope.include?(name)

        seen.add(name)
        just_key = name.justification
        urls = urls_for_criterion(name, self[just_key])
        next if urls.empty?

        fail_status = criterion.suggested? ? CriterionStatus::UNKNOWN : CriterionStatus::UNMET
        handle_single_link_check(
          checker, name, urls, [name.status], just_key,
          fail_status, grace_days, current_time, state
        )
      end
    end
  end

  def urls_for_criterion(criterion_name, justification)
    base_urls =
      case criterion_name
      when :sites_https
        [homepage_url].compact_blank
      when :repo_public
        [repo_url].compact_blank
      else
        []
      end
    (base_urls + LinkChecker.extract_urls_including_flagged(justification)).uniq
  end

  # Collect every URL the scoped check would examine, so the shared status
  # cache can be pre-seeded in one round trip.
  def urls_for_link_check(scope)
    base_urls = []
    base_urls << homepage_url if scope.include?(:homepage_url) && homepage_url.present?
    base_urls << repo_url if scope.include?(:repo_public) && repo_url.present?
    (base_urls + criterion_urls_in_scope(scope)).uniq
  end

  # URLs from the justifications of the criteria in the given scope.
  def criterion_urls_in_scope(scope)
    Criteria.all.select { |name| scope.include?(name) }.flat_map do |name|
      urls_for_criterion(name, self[name.justification])
    end
  end

  # State hash tracking what a link check changed: URLs newly detected,
  # criteria whose grace period expired, and fields that recovered.
  def new_link_check_state
    { newly_detected: {}, expired: {}, recovered: [] }
  end

  # rubocop:disable-next Metrics/MethodLength, Metrics/AbcSize, Metrics/ParameterLists
  def handle_single_link_check(
    checker,
    field_name,
    urls,
    status_keys,
    just_key,
    fail_status,
    grace_days,
    current_time,
    state
  )
    current_just = self[just_key].to_s
    statuses = urls.map { |url| checker.url_status(url) }
    broken_url = urls.zip(statuses).find { |_url, status| status == :broken }&.first
    return if broken_url.nil? && statuses.include?(:skipped)

    if broken_url.nil?
      recover_link_if_flagged(field_name, just_key, current_just, state)
      return
    end
    return if LinkChecker.broken_prefix_url(current_just) == broken_url

    # A future detected date in the user-editable marker restarts the grace
    # period rather than holding it open.
    detected_date = LinkChecker.grace_detected_date(current_just)
    if grace_days.positive? &&
       (detected_date.nil? || detected_date > current_time.to_date ||
        LinkChecker.grace_warning_url(current_just) != broken_url)
      date_str = current_time.to_date.iso8601
      self[just_key] =
        LinkChecker.format_grace_warning(current_just, broken_url, date_str, grace_days)
      state[:newly_detected][field_name] = broken_url
    elsif grace_period_expired?(current_just, grace_days, current_time.to_date)
      status_keys.each { |key| self[key] = fail_status }
      # Fall back to today when there is no grace marker to carry a date
      # (e.g., grace_days <= 0 or a freshly expired URL).
      detected_str = (detected_date || current_time.to_date).iso8601
      self[just_key] = LinkChecker.format_broken_prefix(current_just, broken_url, detected_str)
      state[:expired][field_name] = broken_url
    end
  end

  def recover_link_if_flagged(field_name, just_key, current_just, state)
    return if LinkChecker.grace_detected_date(current_just).nil? &&
              !broken_link_comment?(current_just)

    self[just_key] = LinkChecker.strip_broken_link_markers(current_just)
    state[:recovered] << field_name
  end

  def grace_period_expired?(justification, grace_days, today)
    return true if grace_days <= 0

    detected_date = LinkChecker.grace_detected_date(justification)
    return false if detected_date.nil?

    (today - detected_date).to_i >= grace_days
  end

  # rubocop:disable-next Metrics/MethodLength, Metrics/AbcSize
  def persist_broken_link_changes!(state, grace_days, current_time)
    self.last_link_check_at = current_time
    if state[:expired].any?
      old_metal_level = badge_level
      old_baseline_level = baseline_badge_level
      self.class.transaction do
        reload_broken_link_notification_fields if state[:newly_detected].any?
        queue_broken_link_notifications(state, grace_days)
        update_badge_percentages
        self.class.__send__(
          :record_pending_losses, self, old_metal_level, old_baseline_level
        )
        save!
      end
      self.class.__send__(:purge_project_cdn_data, self)
      notify_if_levels_changed(old_metal_level, old_baseline_level)
    elsif state[:newly_detected].any? || state[:recovered].any?
      self.class.transaction do
        reload_broken_link_notification_fields if state[:newly_detected].any?
        queue_broken_link_notifications(state, grace_days)
        PaperTrail.request(enabled: false) do
          save!(touch: false)
        end
      end
      self.class.__send__(:purge_project_cdn_data, self)
    else
      self.class.write_bookkeeping_columns(
        self, last_link_check_at: current_time
      )
    end
  end

  def reload_broken_link_notification_fields
    pending_value, attempts_value = self.class.where(id: id).lock.pick(
      :pending_broken_link_notifications,
      :broken_link_notification_send_attempts
    )
    self.pending_broken_link_notifications = pending_value
    self.broken_link_notification_send_attempts = attempts_value
  end

  def queue_broken_link_notifications(state, grace_days)
    return if state[:newly_detected].empty?

    pending = JSON.parse(pending_broken_link_notifications.presence || '{}')
    links = pending.fetch('links', {}).merge(
      state[:newly_detected].transform_keys(&:to_s)
    )
    self.pending_broken_link_notifications = JSON.generate(
      'links' => links, 'grace_days' => grace_days
    )
    self.broken_link_notification_send_attempts = 0
  end

  # Returns projects with a pending broken-link warning.
  # @return [ActiveRecord::Relation]
  def self.projects_with_pending_broken_link_notifications
    Project
      .select(BROKEN_LINK_NOTIFICATION_PROJECT_FIELDS)
      .where.not(pending_broken_link_notifications: '')
  end
  private_class_method :projects_with_pending_broken_link_notifications

  # Send current pending broken-link warnings in bounded database batches.
  # @return [Integer] number of emails sent
  # rubocop:disable-next Metrics/MethodLength
  public_class_method def self.send_broken_link_notifications(checker: nil)
    emails_sent = 0
    projects_with_pending_broken_link_notifications.find_each(
      batch_size: BROKEN_LINK_NOTIFICATION_BATCH_SIZE
    ) do |project|
      break if emails_sent >= MAX_BROKEN_LINK_NOTIFICATIONS

      project_checker =
        checker || LinkChecker.new(
          max_total_duration: BROKEN_LINK_NOTIFICATION_MAX_DURATION
        )
      outcome = send_one_broken_link_notification(project, project_checker)
      emails_sent += 1 if outcome == :sent
    end
    emails_sent
  end

  # rubocop:disable-next Metrics/MethodLength, Metrics/AbcSize
  def self.send_one_broken_link_notification(project, checker)
    user = User.select(LOSS_NOTIFY_USER_FIELDS).find_by(id: project.user_id)
    return unless user&.important_notifications? && user.deliverable_email?

    expected_payload = project.pending_broken_link_notifications
    expected_attempts = project.broken_link_notification_send_attempts
    notification = JSON.parse(expected_payload)
    current = current_broken_link_notification(project, notification, checker)
    return if current == :skipped

    if current[:links].empty?
      update_broken_link_notification(
        project, expected_payload, expected_attempts,
        pending_broken_link_notifications: '',
        broken_link_notification_send_attempts: 0
      )
      return
    end

    if current[:links] != notification['links']
      filtered_payload = JSON.generate(
        notification.merge('links' => current[:links])
      )
      return unless update_broken_link_notification(
        project, expected_payload, expected_attempts,
        pending_broken_link_notifications: filtered_payload
      )

      expected_payload = filtered_payload
    end

    ReportMailer.email_broken_links_owner(
      project, current[:links], current[:grace_days]
    ).deliver_now!
    update_broken_link_notification(
      project, expected_payload, expected_attempts,
      pending_broken_link_notifications: '',
      broken_link_notification_send_attempts: 0
    )
    :sent
  rescue StandardError => e
    outcome = classify_send_error(e, project, BROKEN_LINK_NOTIFICATION_KIND)
    record_broken_link_notification_failure(
      project, outcome, expected_payload, expected_attempts
    )
  end
  private_class_method :send_one_broken_link_notification

  # rubocop:disable-next Metrics/MethodLength, Metrics/AbcSize
  def self.current_broken_link_notification(project, notification, checker)
    links = notification['links']
    grace_days = Integer(notification['grace_days'])
    fields =
      links.keys.index_with { |field| broken_link_notification_fields(field) }
    project_fields = fields.values.compact.flat_map do |field|
      [field[:justification], *field[:base_urls]]
    end.uniq
    project_state =
      if project_fields.empty?
        {}
      else
        Project.where(id: project.id).select(*project_fields).first
      end

    current_links = {}
    remaining_days = []
    links.each do |field, url|
      field_data = fields[field]
      next unless field_data && project_state

      justification = project_state[field_data[:justification]].to_s
      current_urls =
        field_data[:base_urls].filter_map do |url_field|
          project_state[url_field]
        end
      current_urls.concat(LinkChecker.extract_urls_including_flagged(justification))
      next if current_urls.exclude?(url)

      marker = LinkChecker::BROKEN_LINK_GRACE_REGEX.match(justification)
      next unless marker && marker[1] == url

      detected_date = LinkChecker.grace_detected_date(justification)
      next unless detected_date

      days_left = grace_days - (Time.now.utc.to_date - detected_date).to_i
      next unless days_left.positive?

      status = checker.url_status(url)
      return :skipped if status == :skipped
      next unless status == :broken

      current_links[field] = url
      remaining_days << days_left
    end
    { links: current_links, grace_days: remaining_days.min }
  end
  private_class_method :current_broken_link_notification

  # rubocop:disable-next Metrics/MethodLength
  def self.broken_link_notification_fields(field)
    if field == 'homepage_url'
      return {
        justification: :homepage_url_justification, base_urls: [:homepage_url]
      }
    end

    criterion = Criteria.all.find { |name| name.to_s == field }
    return unless criterion

    base_urls =
      case criterion
      when :sites_https then [:homepage_url]
      when :repo_public then [:repo_url]
      else []
      end
    { justification: criterion.justification, base_urls: base_urls }
  end
  private_class_method :broken_link_notification_fields

  # rubocop:disable-next Metrics/MethodLength
  def self.update_broken_link_notification(
    project, expected_payload, expected_attempts, columns
  )
    unknown = columns.keys.map(&:to_s) - column_names
    raise ArgumentError, "Not projects columns: #{unknown}" if unknown.any?

    assignments = columns.keys.map { |column| "#{column} = ?" }.join(', ')
    sql = sanitize_sql_array(
      [
        "UPDATE projects SET #{assignments} " \
        'WHERE id = ? AND pending_broken_link_notifications = ? ' \
        'AND broken_link_notification_send_attempts = ?',
        *columns.values, project.id, expected_payload, expected_attempts
      ]
    )
    with_connection { |conn| conn.update(sql) == 1 }
  end
  private_class_method :update_broken_link_notification

  # rubocop:disable-next Metrics/MethodLength
  def self.record_broken_link_notification_failure(
    project, outcome, expected_payload, expected_attempts
  )
    attempts = project.broken_link_notification_send_attempts + 1
    if outcome == :transient_failure &&
       attempts < MAX_NOTIFICATION_ATTEMPTS
      update_broken_link_notification(
        project, expected_payload, expected_attempts,
        broken_link_notification_send_attempts: attempts
      )
      return
    end

    return unless update_broken_link_notification(
      project, expected_payload, expected_attempts,
      pending_broken_link_notifications: '',
      broken_link_notification_send_attempts: attempts
    )

    message =
      'Abandoning pending_broken_link_notifications for project ' \
      "#{project.id} after #{attempts} attempt(s): #{outcome}."
    Rails.logger.error(message)
    Sentry.capture_message(message)
  end
  private_class_method :record_broken_link_notification_failure

  def notify_if_levels_changed(old_metal_level, old_baseline_level)
    notify_single_series_change(
      old_metal_level, badge_level
    )
    notify_single_series_change(
      old_baseline_level, baseline_badge_level
    )
  end

  def notify_single_series_change(old_level, new_level)
    return if new_level == old_level

    ReportMailer.project_status_change(self, old_level, new_level).deliver_now
  end

  # This method is mirrored in assets/project-form.js as getUnmetResult
  # If you change this method, change getUnmetResult accordingly.
  def get_unmet_result(criterion, justification)
    return :criterion_barely if criterion.suggested? || (criterion.should? &&
                               justification_good?(justification))
    return :criterion_justification_required if criterion.should?

    :criterion_failing
  end

  def justification_good?(justification)
    return false if justification.nil? || justification.start_with?('// ')

    justification.length >= MIN_SHOULD_LENGTH
  end

  def need_a_base_url
    return if repo_url.present? || homepage_url.present?

    errors.add :base, I18n.t('error_messages.need_home_page_or_url')
  end

  def to_percentage(portion, total)
    return 0 if portion.zero?
    return 100 if portion >= total

    # Give percentage, but only up to 99% (so "100%" always means "complete")
    # The tertiary operator is clearer & faster than using [...].min
    result = ((portion * 100.0) / total).round
    [result, 99].min
  end

  # Update achieved_..._at & lost_..._at fields given level as number
  # rubocop:disable Metrics/PerceivedComplexity, Metrics/CyclomaticComplexity
  # rubocop:disable-next Metrics/AbcSize, Metrics/MethodLength
  def update_passing_times(level, old_badge_percentage, current_time)
    # Determine level name for field names
    level_name =
      if Sections.section_type(level) == :baseline
        level.to_s.tr('-', '_') # E.g., 'baseline_1'
      else
        COMPLETED_BADGE_LEVELS[level.to_i] # E.g., 'passing'
      end
    current_percentage = badge_percentage_for(level)
    # If something is wrong, don't modify anything!
    return if current_percentage.blank? || old_badge_percentage.blank?

    current_percentage_i = current_percentage.to_i
    old_badge_percentage_i = old_badge_percentage.to_i
    if current_percentage_i >= 100 && old_badge_percentage_i < 100
      self[:"achieved_#{level_name}_at"] = current_time
      first_achieved_field = :"first_achieved_#{level_name}_at"
      if self[first_achieved_field].blank? # First time? Set that too!
        self[first_achieved_field] = current_time
      end
    elsif current_percentage_i < 100 && old_badge_percentage_i >= 100
      self[:"lost_#{level_name}_at"] = current_time
    end
  end
  # rubocop:enable Metrics/PerceivedComplexity, Metrics/CyclomaticComplexity

  # Given numeric level 1+, set the value of
  # achieve_{previous_level_name}_status to either Met or Unmet, based on
  # the achievement of the *previous* level. This is a simple way to ensure
  # that to pass level X when X > 0, you must meet the criteria of level X-1.
  # We *only* set the field if it currently has a different value.
  # When filling in the prerequisites, we do not fill in the justification
  # for them. The justification is only there as it makes implementing this
  # portion of the code simpler.
  # rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity
  # rubocop:disable Metrics/MethodLength
  def update_prereqs(level)
    level = level.to_i
    return if level <= 0

    # The following works because BADGE_LEVELS[1] is 'passing', etc:
    achieved_previous_level = :"achieve_#{BADGE_LEVELS[level]}_status"

    # Update achievement status based on percentage (uses integer comparisons)
    if self[:"badge_percentage_#{level - 1}"] >= 100
      return if self[achieved_previous_level] == CriterionStatus::MET

      self[achieved_previous_level] = CriterionStatus::MET
    else
      return if self[achieved_previous_level] == CriterionStatus::UNMET

      self[achieved_previous_level] = CriterionStatus::UNMET
    end
  end
  # rubocop:enable Metrics/AbcSize, Metrics/CyclomaticComplexity
  # rubocop:enable Metrics/MethodLength

  # Status field conversion happens at the boundaries:
  # - Input: Controller's convert_status_params converts strings → integers
  # - Output: View helper status_radio_button converts integers → strings for display
  # - Internal: Model works exclusively with integers (0,1,2,3)
end
