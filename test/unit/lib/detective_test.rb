# frozen_string_literal: true

# Copyright the OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'

class DetectiveTest < ActiveSupport::TestCase
  # Mock repo_files of a repo that only has a Makefile
  class MockRepoFiles
    def get_info(_path)
      [{ 'type' => 'file', 'name' => 'Makefile', 'html_url' => 'https://example.com/Makefile' }]
    end
  end

  # Check CheckOverridableOutputs itself (in test_helper.rb)
  test 'tests fail if a detective can override an unlisted field' do
    detective = BuildDetective.new
    current = { repo_files: MockRepoFiles.new }
    assert_equal BuildDetective::OUTPUTS, detective.analyze(nil, current).keys

    detective.define_singleton_method(:met_result) { |*args| super(*args).merge(confidence: 4) }
    error = assert_raises(Minitest::Assertion) { detective.analyze(nil, current) }
    assert_match(/BuildDetective must list build_status, build_common_tools_status/, error.message)
  end
end
