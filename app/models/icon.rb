# frozen_string_literal: true

# Copyright 2015-2017, the Linux Foundation, IDA, and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

# This precomputes the text for each icon as safe_html.
# This is a singleton class.  It's complicated enough that
# it's useful to put in its own class.

class Icon
  class << self
    ICONS_TO_GENERATE = %i[
      fa-address-card
      fa-bookmark
      fa-edit
      fa-list
      fa-plus
      fa-sign-in-alt
      fa-sign-out-alt
      fa-times-circle
      fa-user
      fa-user-plus
    ].freeze
    BRAND_ICONS_TO_GENERATE = %i[
      fa-github
    ].freeze

    # Returns the pre-rendered SafeBuffer HTML for icon +key+.
    # @param key [Symbol] icon name, e.g. :'fa-user'
    # @return [ActiveSupport::SafeBuffer] frozen HTML for the icon
    # @raise [KeyError] if key is not a registered icon name
    # rubocop:disable-next Style/HashLookupMethod
    def [](key)
      # Use fetch, not ICON_DATA[key], so we discover missing keys
      ICON_DATA.fetch(key)
    end

    # Returns all registered icon keys. Useful for debugging.
    # Not "delegate": the method it generates can't see ICON_DATA from here.
    # @return [Array<Symbol>] list of icon keys
    # rubocop:disable-next Rails/Delegate
    def keys
      ICON_DATA.keys
    end

    # Default class.
    # Unfortunately, rubocop doesn't realize that concatenating
    # constants we define is safe.
    # rubocop: disable-next Rails/OutputSafety
    FA_HTML_SAFE = 'fa'.html_safe

    private

    # Pre-renders the HTML for every registered icon.
    # @return [Hash{Symbol => ActiveSupport::SafeBuffer}] frozen HTML by icon
    def build_icon_data
      icon_data = ICONS_TO_GENERATE.index_with { |name| my_icon_tag(name.to_s) }
      # Brands must be handled specially
      fab_html_safe = 'fab'.html_safe
      BRAND_ICONS_TO_GENERATE.each do |name|
        icon_data[name] = my_icon_tag(name.to_s, fab_html_safe)
      end
      icon_data.freeze
    end

    # Returns the tag for a given icon as a SafeBuffer.
    # In font-awesome 5, the category "fab" is used for brands.
    # Currently we use an icon file; in the future we
    # might use a reference to an SVG or SVG sprite.
    # Note: Double-check loading of the language icon if you change things.
    # I needed to handle it specially using this approach.
    def my_icon_tag(icon, category = FA_HTML_SAFE)
      # Unfortunately, rubocop doesn't realize that concatenating
      # constants we define is safe.
      # rubocop: disable Rails/OutputSafety
      res = ''.html_safe
      res.safe_concat('<i class="')
      res += category
      res.safe_concat(' ')
      res += icon
      res.safe_concat('" aria-hidden="true"></i>&nbsp;')
      # rubocop: enable Rails/OutputSafety
      res.freeze
    end
  end

  # The HTML for every icon, built once as the class loads. This is last
  # because it calls the methods above. Threads share it, and that's safe
  # for the same reasons as Badge::BADGES: the class loads only once, and
  # it's frozen.
  ICON_DATA = build_icon_data
end
