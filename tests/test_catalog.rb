require 'minitest/autorun'
require 'json'
require 'open3'
require 'tmpdir'
require 'fileutils'
require_relative '../scripts/sync_catalog'

class CatalogTest < Minitest::Test
  SCRIPT = File.expand_path('../scripts/sync_catalog.rb', __dir__)
  PATH_PREFIX = '/eco/adapter/DM8/'
  def setup
    @dir = Dir.mktmpdir
    # The CLI sees only the fixture transport. Unknown endpoints fail closed.
    File.write(File.join(@dir, 'curl'), <<~'SH')
      #!/bin/sh
      for last do :; done
      case "$last" in
        */page/data) file=page ;;
        */download/8/1/*) file="item-${last##*/}" ;;
        *) exit 22 ;;
      esac
      [ -f "$file" ] || exit 22
      /bin/cat "$file"
    SH
    File.chmod(0755, File.join(@dir, 'curl'))
    @cpu = {cpuName: ' X86 ', cpuId: 1, osInfos: []}
    @group = {type: 'native', dbVersionName: 'DM8', dbVersion: 8, dataSelectInfos: [@cpu]}
  end

  def fixture(name, result)
    File.write(File.join(@dir, name), JSON.generate(success: true, result: result))
  end

  def package(id, name, file)
    @cpu[:osInfos] << {id: id, name: name}
    fixture("item-#{id}", dmVersion: 8, cpu: 1, os: id, url: PATH_PREFIX + file)
  end

  def invoke
    fixture('page', dm8Data: [@group, {type: ' Docker '}])
    Open3.capture2e({'PATH' => @dir + ':/usr/bin'}, RbConfig.ruby, '-r', File.expand_path('catalog_trace.rb', __dir__),
                   "-e", '$0 = ARGV.shift; load $0', SCRIPT, 'catalog.json', 'catalog.tsv', chdir: @dir)
  end

  def test_cli_outputs_and_coverage
    package(3, 'Windows', 'windows.zip')
    package(2, '麒麟 10 SP3', 'alternate.iso')
    package(1, 'RH7', 'dm8_x86_rh7_64.zip')
    out, status = invoke
    assert status.success?, out
    entries = JSON.parse(File.read(File.join(@dir, 'catalog.json')))
    assert_equal ['RH7', 'Windows', '麒麟 10 SP3'], entries.map { |row| row.fetch('os') }
    expected = "X86\trhel7\thttps://download.dameng.com#{PATH_PREFIX}dm8_x86_rh7_64.zip\n" \
               "X86\tkylin10sp3\thttps://download.dameng.com#{PATH_PREFIX}alternate.iso\n"
    assert_equal expected, File.read(File.join(@dir, 'catalog.tsv'))
    lines = JSON.parse(File.read(File.join(@dir, 'coverage.json')))
    hits = lines.count(&:positive?)
    puts "scripts/sync_catalog.rb: #{hits}/#{lines.size} (#{format('%.2f', 100.0 * hits / lines.size)}%)"
    assert_operator lines.size, :>, 0
    assert_operator hits * 100, :>=, lines.size * 95
  end

  def test_reject_inconsistent_download
    package(1, 'RH7', 'package.zip')
    fixture('item-1', dmVersion: 8, cpu: 2, os: 1, url: '/eco/a.zip')
    out, status = invoke
    refute status.success?
    assert_includes out, 'Unexpected package'
    refute File.exist?(File.join(@dir, 'catalog.json'))
  end

  def test_missing_response_and_unsafe_path
    package(1, 'RH7', '../wrong.zip')
    out, status = invoke
    refute status.success?
    assert_includes out, 'Unexpected download path'
    File.unlink(File.join(@dir, 'item-1'))
    out, status = invoke
    refute status.success?
    assert_includes out, 'Request failed'
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end
end

class CatalogIndexTest < Minitest::Test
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

class CatalogResponseTest < Minitest::Test
  def setup
    @system = {'id' => 3, 'name' => ' RHEL7 '}
    @cpu = {'cpuId' => 2, 'cpuName' => ' X86 ', 'osInfos' => [@system]}
    @group = {'type' => 'Linux', 'dbVersionName' => 'DM8', 'dbVersion' => 1, 'dataSelectInfos' => [@cpu]}
    @package = {'dmVersion' => '1', 'cpu' => '2', 'os' => '3', 'url' => '/eco/adapter/DM8/dm8_x86_rh7_64.zip'}
    @replies = {'page/data' => {'dm8Data' => @group}, 'download/1/2/3' => @package}
  end

  def rows
    Catalog.stub(:request, @replies.method(:fetch)) { Catalog.rows }
  end

  def test_single_group_json_and_linux_index
    expected = {version: 'DM8', platform: 'Linux', cpu: 'X86', os: 'RHEL7',
                os_release: {id: 'rhel', version_id: '7', service_pack: ''},
                url: 'https://download.dameng.com/eco/adapter/DM8/dm8_x86_rh7_64.zip'}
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
    @replies['download/1/2/4'] = @package.merge('os' => 4, 'url' => '/eco/adapter/DM8/setup.exe')
    @replies['download/1/2/5'] = @package.merge('os' => 5, 'url' => '/eco/adapter/DM8/DMInstall.bin')
    entries = rows
    assert_equal %w[CentOS7 RHEL7 Windows], entries.map { |row| row[:os] }
    assert_nil entries.last[:os_release]
    assert_equal ["X86\tcentos7\thttps://download.dameng.com/eco/adapter/DM8/DMInstall.bin\n",
                  "X86\trhel7\thttps://download.dameng.com/eco/adapter/DM8/dm8_x86_rh7_64.zip\n"],
                 Catalog.linux_index(entries).lines
  end

  def test_prefers_filename_and_falls_back_to_display_name
    assert_equal({id: 'kylin', version_id: '10', service_pack: 'sp3'},
                 Catalog.os_release('/eco/adapter/DM8/dm8_arm64_Kylin10_SP3_64.ISO', 'Other'))
    assert_equal({id: 'uos', version_id: '20', service_pack: ''},
                 Catalog.os_release('/eco/adapter/DM8/DMInstall.bin', '统信 UOS 20'))
    assert_equal({id: 'kylin', version_id: '10', service_pack: 'sp2'},
                 Catalog.os_release('/eco/adapter/DM8/DMInstall.bin', '麒麟 10 SP2'))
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
    ['/eco/../image.iso', 'https://example.com/eco/adapter/DM8/image.iso'].each do |path|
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
