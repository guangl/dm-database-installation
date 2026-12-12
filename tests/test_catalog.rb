require 'minitest/autorun'
require 'json'
require 'open3'
require 'tmpdir'
require 'fileutils'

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
    Open3.capture2e({'PATH' => @dir}, RbConfig.ruby, '-r', File.expand_path('catalog_trace.rb', __dir__),
                   SCRIPT, 'catalog.json', 'catalog.tsv', chdir: @dir)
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
