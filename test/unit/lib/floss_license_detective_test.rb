# frozen_string_literal: true

# Copyright 2015-2017, the Linux Foundation, IDA, and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'test_helper'

class FlossLicenseDetectiveTest < ActiveSupport::TestCase
  setup do
    # @user = User.new(name: 'Example User', email: 'user@example.com',
    #                 password: 'p@$$w0rd', password_confirmation: 'p@$$w0rd')
  end

  test 'MIT is OSS' do
    results = FlossLicenseDetective.new.analyze(nil, license: 'MIT')

    assert results.key?(:floss_license_osi_status)
    assert results[:floss_license_osi_status].key?(:value)
    assert results[:floss_license_osi_status][:value] == CriterionStatus::MET
    assert results[:floss_license_osi_status][:confidence] == 5

    assert results.key?(:floss_license_status)
    assert results[:floss_license_status].key?(:value)
    assert results[:floss_license_status][:value] == CriterionStatus::MET
    assert results[:floss_license_status][:confidence] == 5

    # Also checks baseline criteria (license meets OSI/FSF definition)
    assert results.key?(:osps_le_02_01_status)
    assert results[:osps_le_02_01_status][:value] == CriterionStatus::MET
    assert results[:osps_le_02_01_status][:confidence] == 5
  end

  test 'GPL-2.0+ is OSS' do
    results = FlossLicenseDetective.new.analyze(nil, license: 'GPL-2.0+')

    assert results.key?(:floss_license_osi_status)
    assert results[:floss_license_osi_status].key?(:value)
    assert results[:floss_license_osi_status][:value] == CriterionStatus::MET
    assert results[:floss_license_osi_status][:confidence] == 5

    assert results.key?(:floss_license_status)
    assert results[:floss_license_status].key?(:value)
    assert results[:floss_license_status][:value] == CriterionStatus::MET
    assert results[:floss_license_status][:confidence] == 5
  end

  test 'Apache-2.0 is OSS' do
    results = FlossLicenseDetective.new.analyze(nil, license: 'Apache-2.0')

    assert results.key?(:floss_license_osi_status)
    assert results[:floss_license_osi_status].key?(:value)
    assert results[:floss_license_osi_status][:value] == CriterionStatus::MET
    assert results[:floss_license_osi_status][:confidence] == 5

    assert results.key?(:floss_license_status)
    assert results[:floss_license_status].key?(:value)
    assert results[:floss_license_status][:value] == CriterionStatus::MET
    assert results[:floss_license_status][:confidence] == 5
  end

  test 'PROPRIETARY is probably not OSI-approved' do
    results = FlossLicenseDetective.new.analyze(nil, license: 'PROPRIETARY')

    assert results.key?(:floss_license_osi_status)
    assert results[:floss_license_osi_status].key?(:value)
    assert results[:floss_license_osi_status][:value] == CriterionStatus::UNMET
  end

  test 'Well-known non-OSS licenses are certainly not OSS' do
    [
      'Proprietary', 'PROPRIETARY', ' proprietary ', 'BUSL-1.1', 'busl-1.1',
      'SSPL', 'SSPL-1.0', 'Elastic-2.0', 'FSL-1.1-ALv2', 'PolyForm-Small-Business-1.0.0',
      'CC-BY-NC-4.0', 'CC-BY-NC-SA-4.0', 'CC-BY-ND-4.0'
    ].each do |license|
      results = FlossLicenseDetective.new.analyze(nil, license: license)
      FlossLicenseDetective::OUTPUTS.each do |field|
        assert_equal CriterionStatus::UNMET, results[field][:value], "#{license} #{field}"
        assert_equal 5, results[field][:confidence], "#{license} #{field}"
        assert_includes results[field][:explanation], license.strip
      end
    end
  end

  test 'Suggested licenses are labeled "not open source" iff certainly not OSS' do
    form = Rails.root.join('app/views/projects/_form_basics.html.erb').read
    datalist = form[%r{<datalist[^>]*id="license_list">.*?</datalist>}m]
    options = datalist.scan(%r{<option value="([^"]+)">(.*?)</option>})
    labeled, unlabeled = options.partition { |_, text| text.include?('not open source') }
    assert_not_empty labeled
    assert_not_empty unlabeled
    not_oss = FlossLicenseDetective::NOT_OSS_LICENSE
    labeled.map(&:first).each { |license| assert_match not_oss, license }
    unlabeled.map(&:first).each { |license| assert_no_match not_oss, license }
  end

  test 'Licenses that are or might be OSS are never categorized as non-OSS' do
    [
      'Proprietary OR GPL-2.0-only', 'GPL-2.0-only OR Proprietary',
      '(Proprietary OR GPL-2.0-only)', 'BUSL-1.1 OR MIT', "Proprietary\nOR MIT",
      'BSL-1.0', 'BSL-1.1', 'CC0-1.0', 'CC-BY-4.0', 'CC-BY-SA-4.0', 'NOASSERTION', 'Unlisted'
    ].each do |license|
      results = FlossLicenseDetective.new.analyze(nil, license: license)
      certain_unmet =
        results.values.select do |data|
          data[:value] == CriterionStatus::UNMET && data[:confidence] >= Chief::CONFIDENCE_OVERRIDE
        end
      assert_empty certain_unmet, license
    end
  end

  test 'Assume nothing for complicated situations' do
    results = FlossLicenseDetective.new.analyze(
      nil, license: '(GPL-2.0 WITH CLASSPATH'
    )
    assert results == {}
  end
end
