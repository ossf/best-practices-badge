// frozen_string_literal: true

// Copyright the Linux Foundation and the
// OpenSSF Best Practices badge contributors
// SPDX-License-Identifier: MIT

// Progressive enhancement for automation highlighting
// Scrolls to first overridden field (orange highlight).
// See openHighlightedPanels in project-form.js for opening their panels.

document.addEventListener('DOMContentLoaded', function() {
  // Scroll to first overridden field (orange) if URL has anchor
  // Overridden fields are more important than automated fields
  if (window.location.hash) {
    setTimeout(function() {
      var targetId = 'criterion-' + window.location.hash.substring(1);
      var target = document.getElementById(targetId);
      if (target && target.classList.contains('highlight-overridden')) {
        target.scrollIntoView({ behavior: 'smooth', block: 'center' });

        // Set focus for keyboard navigation
        var focusable = target.querySelector('input, select, textarea');
        if (focusable) {
          focusable.focus();
        }
      }
    }, 500); // Delay to allow panel expansion animation
  }
});
