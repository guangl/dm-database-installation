# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../scripts/sync_catalog'

class CatalogTest < Minitest::Test
  PATH = '/eco/adapter/DM8/202611/dm8_20261109_x86_rh7_64.zip'
  URL = "https://download.dameng.com#{PATH}"
  LINUX = {cpu: 'X86', os_release: {id: 'rhel', version_id: '7', service_pack: ''}, url: URL}.freeze

  def test_release_prefers_filename_and_preserves_service_pack
    assert_equal LINUX[:os_release], Catalog.os_release(PATH, 'CentOS7')
    assert_equal({id: 'kylin', version_id: '10', service_pack: 'sp3'},
                 Catalog.os_release('dm8_20261109_x86_Kylin10_SP3_64.ISO', '麒麟'))
    assert_equal({id: 'ubuntu', version_id: '22.04', service_pack: ''}, Catalog.os_release('DMInstall.bin', 'Ubuntu 22.04'))
    assert_nil Catalog.os_release('unknown', 'Ubuntu 22..04')
    assert_nil Catalog.os_release('win_64.zip', 'Win_64')
  end

  def test_index_skips_non_linux_rows_but_requires_a_usable_target
    windows = {os_release: nil}
    assert_equal "X86\trhel7\t#{URL}\n", Catalog.linux_index([windows, LINUX])
    assert_raises(RuntimeError) { Catalog.linux_index([windows]) }
  end

  def test_index_refuses_ambiguous_target_and_malformed_fields
    assert_raises(RuntimeError) { Catalog.linux_index([LINUX, LINUX.merge(cpu: 'x86')]) }
    assert_raises(RuntimeError) { Catalog.linux_index([LINUX.merge(cpu: "X86\t")]) }
    [URL.sub('https:', 'http:'), URL.sub('DM8', 'DM7'), "#{URL}?raw=1", "#{URL}/../other.iso",
     URL.sub('.zip', '.exe')].each do |url|
      assert_raises(RuntimeError, url) { Catalog.linux_index([LINUX.merge(url: url)]) }
    end
  end

  def catalog_rows(os)
    cpu = {'cpuId' => 2, 'cpuName' => ' X86 ', 'osInfos' => [{'id' => 3, 'name' => 'RHEL 7'}]}
    group = {'dbVersion' => 1, 'dbVersionName' => 'DM8', 'type' => 'X86平台', 'dataSelectInfos' => [cpu]}
    responses = {
      'page/data' => {'dm8Data' => [{'type' => 'Docker'}, group]},
      'download/1/2/3' => {'dmVersion' => 1, 'cpu' => 2, 'os' => os, 'url' => PATH}
    }
    Catalog.stub(:request, ->(endpoint) { responses.fetch(endpoint) }) { Catalog.rows }
  end

  def test_resolves_only_native_packages_and_checks_response_ids
    assert_equal [LINUX.merge(version: 'DM8', platform: 'X86平台', os: 'RHEL 7')], catalog_rows(3)
    assert_raises(RuntimeError) { catalog_rows(4) }
  end
end
