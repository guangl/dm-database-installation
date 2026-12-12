# frozen_string_literal: true
require 'minitest/autorun'
require 'tmpdir'
require_relative '../scripts/sync_catalog'

class CatalogTest < Minitest::Test
  def setup
    @system = {'id' => 3, 'name' => ' RHEL7 '}
    @cpu = {'cpuId' => 2, 'cpuName' => ' X86 ', 'osInfos' => [@system]}
    @group = {'type' => 'Linux', 'dbVersionName' => 'DM8', 'dbVersion' => 1, 'dataSelectInfos' => [@cpu]}
    @package = {'dmVersion' => '1', 'cpu' => '2', 'os' => '3', 'url' => '/eco/dm8_x86_rh7_64.zip'}
    @replies = {'page/data' => {'dm8Data' => @group}, 'download/1/2/3' => @package}
  end

  def rows
    Catalog.rows(@replies.method(:fetch))
  end

  def test_single_group_json_and_linux_index
    expected = {version: 'DM8', platform: 'Linux', cpu: 'X86', os: 'RHEL7',
                os_release: {id: 'rhel', version_id: '7', service_pack: ''},
                url: 'https://download.dameng.com/eco/dm8_x86_rh7_64.zip'}
    assert_equal [expected], rows
    Dir.mktmpdir do |dir|
      json = File.join(dir, 'catalog.json')
      tsv = File.join(dir, 'catalog.tsv')
      Catalog.write(rows, json)
      assert_equal JSON.pretty_generate([expected]) + "\n", File.read(json)
      Catalog.write(rows, json, tsv)
      assert_equal "X86\trhel7\t#{expected[:url]}\n", File.read(tsv)
    end
  end

  def test_skips_docker_sorts_packages_and_keeps_unknown_targets_out_of_index
    @replies['page/data']['dm8Data'] = [{'type' => ' Docker '}, @group]
    @cpu['osInfos'] << {'id' => 4, 'name' => 'Windows'}
    @cpu['osInfos'] << {'id' => 5, 'name' => 'CentOS7'}
    @replies['download/1/2/4'] = @package.merge('os' => 4, 'url' => '/eco/setup.exe')
    @replies['download/1/2/5'] = @package.merge('os' => 5, 'url' => '/eco/DMInstall.bin')
    entries = rows
    assert_equal %w[CentOS7 RHEL7 Windows], entries.map { |row| row[:os] }
    assert_nil entries.last[:os_release]
    assert_equal ["X86\tcentos7\thttps://download.dameng.com/eco/DMInstall.bin\n",
                  "X86\trhel7\thttps://download.dameng.com/eco/dm8_x86_rh7_64.zip\n"],
                 Catalog.linux_index(entries).lines
  end

  def test_prefers_filename_and_falls_back_to_display_name
    assert_equal({id: 'kylin', version_id: '10', service_pack: 'sp3'},
                 Catalog.os_release('/eco/dm8_arm64_Kylin10_SP3_64.ISO', 'Other'))
    assert_equal({id: 'uos', version_id: '20', service_pack: ''},
                 Catalog.os_release('/eco/DMInstall.bin', '统信 UOS 20'))
    assert_equal({id: 'kylin', version_id: '10', service_pack: 'sp2'},
                 Catalog.os_release('/eco/DMInstall.bin', '麒麟 10 SP2'))
  end

  def test_rejects_invalid_or_empty_platforms
    @cpu['osInfos'] = []
    assert_match(/Missing OS list/, assert_raises(RuntimeError) { rows }.message)
    @group['dataSelectInfos'] = []
    assert_match(/Empty CPU list/, assert_raises(RuntimeError) { rows }.message)
    @group['dbVersionName'] = 'DM7'
    assert_match(/Unexpected version/, assert_raises(RuntimeError) { rows }.message)
    @group['type'] = 'DOCKER'
    assert_match(/Empty native DM8 catalog/, assert_raises(RuntimeError) { rows }.message)
  end

  def test_rejects_bad_request_ids_and_mismatched_packages
    @package['os'] = 4
    assert_match(/Unexpected package/, assert_raises(RuntimeError) { rows }.message)
    @system['id'] = '3/4'
    assert_match(/Invalid catalog ids/, assert_raises(RuntimeError) { rows }.message)
  end

  def test_rejects_non_vendor_paths
    ['/eco/../image.iso', 'https://example.com/eco/image.iso'].each do |path|
      @package['url'] = path
      assert_match(/Unexpected download path/, assert_raises(RuntimeError) { rows }.message)
    end
  end

  def test_validates_index_before_writing_either_file
    @cpu['cpuName'] = "X\t86"
    Dir.mktmpdir do |dir|
      json = File.join(dir, 'catalog.json')
      tsv = File.join(dir, 'catalog.tsv')
      assert_raises(RuntimeError) { Catalog.write(rows, json, tsv) }
      assert_empty Dir.children(dir)
    end
  end
end
