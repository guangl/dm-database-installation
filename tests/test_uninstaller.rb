# frozen_string_literal: true

require_relative 'support/simulated_host'

class UninstallerTest < Minitest::Test
  SHELL = 'bash'

  def setup
    @root = File.realpath(Dir.mktmpdir)
    @home = File.join(@root, 'dm software')
    @data = File.join(@root, 'external', 'MYDB')
    FileUtils.mkdir_p([@data, File.join(@home, 'bin')])
    File.write(File.join(@data, 'dm.ini'), "INSTANCE_NAME = APP # instance\n")
    File.write(File.join(@data, 'SYSTEM.DBF'), 'database')
    FileUtils.touch([File.join(@home, 'bin/dmserver'), *%w[DmServiceAPP.service DmAPService.service].map { |n| File.join(@root, n) }])
    @record = File.join(@root, 'record')
    Dir.mkdir(@record, 0700)
    @env = SimulatedHost.environment(@root, @home, 'ok').merge('DM_INSTALL_DIR' => @home,
                                                               'INSTANCE_NAME' => 'APP', 'DB_NAME' => 'MYDB')
    %w[user group mountinfo].each { |name| FileUtils.touch(File.join(@root, name)) }
    File.write(File.join(@record, 'account'), "dmdba:x:1200:1200::#{@root}/dmdba:/bin/bash\n")
    File.write(File.join(@record, 'gid'), "1200\n")
    write_objects
  end

  def write_objects
    layout = ['APP', 'MYDB', @home, File.dirname(@data), File.join(@root, 'dmdba'), '']
    File.binwrite(File.join(@record, 'layout'), layout.join("\0"))
    entries = [@home, File.dirname(@data)].map do |path|
      st = File.stat(path)
      ['tree', "#{st.dev}:#{st.ino}", path, ''].join("\0")
    end
    File.binwrite(File.join(@record, 'objects'), entries.join)
    write_checksums
  end

  def write_checksums
    sums = %w[layout objects account gid].map { |f| "#{Digest::SHA256.file(File.join(@record, f))}  #{f}\n" }
    File.write(File.join(@record, 'complete'), sums.join)
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def invoke(scenario, *args, **options)
    env = @env.merge('SCENARIO' => scenario, 'DM_DATA_DIR' => File.dirname(@data))
    SimulatedHost.uninstall(env, *args, shell: self.class::SHELL, **options)
  end

  def test_truncated_pipe_does_not_begin_removal
    script = SimulatedHost.truncate(SimulatedHost::UNINSTALLER)
    _, status = invoke('ok', '--yes', script: script)
    refute status.success?
    %w[lock stops record/removing].each { |path| refute File.exist?(File.join(@root, path)) }
    assert File.file?(File.join(@record, 'complete'))
    assert_equal 'database', File.read(File.join(@data, 'SYSTEM.DBF'))
  end

  def test_preview_and_remove
    output, status = invoke('ok')
    assert status.success?, output
    refute File.exist?(File.join(@root, 'stops'))
    output, status = invoke('ok', '--yes')
    assert status.success?, output
    assert_equal %w[DmServiceAPP.service DmAPService.service], File.readlines(File.join(@root, 'stops'), chomp: true)
    refute File.exist?(@data)
    refute File.exist?(@record)
  end

  def test_default_nested_data_and_partially_removed_service
    nested = File.join(@home, 'data/MYDB')
    FileUtils.mkdir_p(File.dirname(nested))
    FileUtils.mv(@data, nested)
    @data = nested
    write_objects
    File.unlink(File.join(@root, 'DmServiceAPP.service'))
    output, status = invoke('ok', '--yes')
    assert status.success?, output
    refute File.exist?(nested)
  end

  def test_replaced_tree_and_nested_mount_refused_before_stopping
    File.write(File.join(@root, 'mountinfo'), "10 1 8:1 / #{@data}/nested rw - ext4 /dev/x rw\n")
    refute invoke('ok', '--yes').last.success?
    File.truncate(File.join(@root, 'mountinfo'), 0)
    File.rename(@home, @home + '.original')
    Dir.mkdir(@home)
    refute invoke('ok', '--yes').last.success?
    refute File.exist?(File.join(@root, 'stops'))
  end

  def test_legacy_refused_before_stopping
    FileUtils.remove_entry(@record)
    refute invoke('ok', '--yes').last.success?
    refute File.exist?(File.join(@root, 'stops'))
  end

  def test_corrupt_record_refused_before_stopping
    File.truncate(File.join(@record, 'objects'), 0)
    refute invoke('ok', '--yes').last.success?
    refute File.exist?(File.join(@root, 'stops'))
  end

  def test_missing_account_home_refused_even_with_matching_checksums
    File.binwrite(File.join(@record, 'layout'), ['APP', 'MYDB', @home, File.dirname(@data), ''].join("\0"))
    write_checksums
    output, status = invoke('ok', '--yes')
    refute status.success?
    assert_includes output, '安装布局不完整'
    refute File.exist?(File.join(@root, 'stops'))
    refute File.exist?(File.join(@record, 'removing'))
  end

  def test_retry_after_partial_removal
    FileUtils.touch(File.join(@record, 'removing'))
    File.unlink(File.join(@root, 'DmServiceAPP.service'))
    FileUtils.remove_entry(@home)
    out, status = invoke('ok', '--yes')
    assert status.success?, out
    refute File.exist?(@record)
    refute File.exist?(@data)
  end

  def test_wrong_instance
    File.write(File.join(@data, 'dm.ini'), "INSTANCE_NAME = OTHER\n")
    refute invoke('ok', '--yes').last.success?
    refute File.exist?(File.join(@root, 'stops'))
  end

  def test_shared_install_lock_and_stop_failure
    %w[shared locked].each do |scenario|
      refute invoke(scenario, '--yes').last.success?
      refute File.exist?(File.join(@root, 'stops'))
    end
    refute invoke('stuck', '--yes').last.success?
    assert File.exist?(File.join(@root, 'DmServiceAPP.service'))
    assert File.exist?(File.join(@home, 'bin/dmserver'))
  end
end

class ZshUninstallerTest < UninstallerTest
  SHELL = 'zsh'
end
