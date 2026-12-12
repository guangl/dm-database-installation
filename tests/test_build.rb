# frozen_string_literal: true

require 'minitest/autorun'
require 'fileutils'
require 'open3'
require 'tmpdir'
require 'rbconfig'

class BuildTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)

  def build(dir, *options)
    Open3.capture2e(RbConfig.ruby, File.join(dir, 'scripts/build.rb'), *options)
  end

  def test_rebuild_and_check_from_outside_checkout
    Dir.mktmpdir do |dir|
      FileUtils.cp_r(File.join(ROOT, 'src'), dir)
      FileUtils.mkdir(File.join(dir, 'scripts'))
      FileUtils.cp(File.join(ROOT, 'scripts/build.rb'), File.join(dir, 'scripts'))
      output, status = build(dir)
      assert status.success?, output
      scripts = %w[install uninstall].map { |name| "#{name}-dameng-dm8-standalone-linux.sh" }
      scripts.each do |script|
        path = File.join(dir, script)
        assert File.executable?(path)
        assert FileUtils.compare_file(File.join(ROOT, script), path)
      end

      File.open(File.join(dir, 'src/shared/record.sh'), 'a') { |file| file.puts '# changed' }
      output, status = build(dir, '--check')
      refute status.success?
      scripts.each do |script|
        assert_includes output, script
        assert FileUtils.compare_file(File.join(ROOT, script), File.join(dir, script))
      end
      assert build(dir).last.success?
      assert build(dir, '--check').last.success?
    end
  end
end
