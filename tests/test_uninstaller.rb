require 'minitest/autorun'
require 'tmpdir'
require 'open3'
require 'fileutils'
require 'digest'

class UninstallerTest < Minitest::Test
  SCRIPT = File.read(File.expand_path('../uninstall-dameng-dm8-standalone-linux.sh', __dir__))
  HOST = <<~'SH'
    uname() { echo Linux; }
    realpath() { command "$REALPATH" "$@"; }
    stat() {
      if [[ $2 == '%u:%a' ]]; then echo 0:700; else command "$STAT" "$@"; fi
    }
    rmdir() { command "$RMDIR" "$@"; }
    rm() { command "$RM" "$@"; }
    getent() {
      case $1 in
        passwd) echo 'dmdba:x:123:123::/home/dmdba:/bin/bash';;
        group) echo 'dinstall:x:123:';;
      esac
    }
    id() { echo 123; }
    flock() { [[ $scenario != locked ]]; }
    runuser() { shift 3; "$@"; }
    systemctl() {
      case $1 in
        list-unit-files) echo 'DmServiceAPP.service enabled';;
        list-units) if [[ $scenario == shared ]]; then echo 'DmServiceOTHER.service loaded'; fi;;
        show)
          case $3 in
            LoadState) if [[ -e $root/$4 ]]; then echo LoadState=loaded; else echo LoadState=not-found; return 4; fi;;
            FragmentPath) echo "FragmentPath=$root/$4";;
            ExecStart) echo "ExecStart={ path=${DM_INSTALL_DIR}/bin/${4%.service} ; ... }";;
          esac;;
        stop)
          echo "$2" >> "$root/stops"
          if [[ $scenario == changed ]]; then echo 'INSTANCE_NAME = OTHER' > "$DM_DATA_DIR/MYDB/dm.ini"; fi
          [[ $scenario != stuck ]] ;;
        disable|daemon-reload) :;;
        *) return 1;;
      esac
    }
  SH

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
    File.write(File.join(@record, 'layout'), ['APP', 'MYDB', @home, File.dirname(@data), '/home/dmdba', ''].join("\0"))
    File.write(File.join(@record, 'account'), "dmdba:x:123:123::/home/dmdba:/bin/bash\n")
    File.write(File.join(@record, 'gid'), "123\n")
    write_objects
    FileUtils.touch(File.join(@root, 'mountinfo'))
    @script = SCRIPT.sub('set -euo', HOST + "\nset -euo").sub('EUID == 0', '1')
                    .gsub('/run/lock', '"$root"').gsub('/var/lib/dm8-standalone-install', '"$root/record"')
                    .gsub('/proc/self/mountinfo', '"$root/mountinfo"').sub('/usr/lib/systemd/system/$name', '$root/$name')
  end

  def write_objects(extra = {})
    entries = [@home, File.dirname(@data)].map do |path|
      st = File.stat(path)
      ['tree', "#{st.dev}:#{st.ino}", path, ''].join("\0")
    end
    extra.each do |path, kind|
      st = File.stat(path)
      entries << [kind, "#{st.dev}:#{st.ino}", path, ''].join("\0")
    end
    File.binwrite(File.join(@record, 'objects'), entries.join)
    sums = %w[layout objects account gid].map { |f| "#{Digest::SHA256.file(File.join(@record, f))}  #{f}\n" }
    File.write(File.join(@record, 'complete'), sums.join)
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def invoke(scenario, *args)
    env = {'root' => @root, 'DM_INSTALL_DIR' => @home, 'DM_DATA_DIR' => File.dirname(@data),
           'INSTANCE_NAME' => 'APP', 'DB_NAME' => 'MYDB', 'scenario' => scenario}
    %w[stat realpath rm rmdir].each do |name|
      env[name.upcase] = ENV.fetch('PATH').split(':').map { |dir| File.join(dir, "g#{name}") }.find { |p| File.executable?(p) } || name
    end
    Open3.capture2e(env, 'bash', '-s', '--', *args, stdin_data: @script)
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
    File.binwrite(File.join(@record, 'layout'), ['APP', 'MYDB', @home, File.dirname(nested), '/home/dmdba', ''].join("\0"))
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

  def test_retry_after_partial_removal
    FileUtils.touch(File.join(@record, 'removing'))
    File.unlink(File.join(@root, 'DmServiceAPP.service'))
    FileUtils.remove_entry(@home)
    out, status = invoke('ok', '--yes')
    assert status.success?, out
    refute File.exist?(@record)
    refute File.exist?(@data)
  end

  def test_retry_checks_configuration_after_failed_stop
    refute invoke('stuck', '--yes').last.success?
    ini = File.join(@data, 'dm.ini')
    File.unlink(ini)
    refute invoke('ok', '--yes').last.success?
    File.write(ini, "INSTANCE_NAME = OTHER\n")
    # 旧版卸载器在停服前就留下此标记。
    FileUtils.touch(File.join(@record, 'removing'))
    refute invoke('ok', '--yes').last.success?
    assert_equal ['DmServiceAPP.service'], File.readlines(File.join(@root, 'stops'), chomp: true)
    assert File.exist?(File.join(@data, 'SYSTEM.DBF'))
  end

  def test_configuration_changed_during_stop
    refute invoke('changed', '--yes').last.success?
    refute File.exist?(File.join(@record, 'removing-files'))
    assert File.exist?(File.join(@data, 'SYSTEM.DBF'))
  end

  def test_retry_during_file_removal
    FileUtils.touch(%w[removing removing-files].map { |name| File.join(@record, name) })
    ini = File.join(@data, 'dm.ini')
    File.write(ini, "INSTANCE_NAME = OTHER\n")
    refute invoke('ok', '--yes').last.success?
    File.unlink(ini)
    out, status = invoke('ok', '--yes')
    assert status.success?, out
    refute File.exist?(@record)
  end

  def test_retry_after_data_already_removed
    FileUtils.touch(File.join(@record, 'removing'))
    FileUtils.remove_entry(File.dirname(@data))
    out, status = invoke('ok', '--yes')
    assert status.success?, out
    refute File.exist?(@record)
  end

  def test_legacy_home_and_shared_parent_are_preserved
    account = File.join(@root, 'dmdba')
    parent = File.join(@root, 'versions')
    FileUtils.mkdir_p([account, File.join(parent, 'other')])
    File.write(File.join(account, '.backup'), 'keep')
    File.rename(@home, File.join(parent, 'app'))
    @home = File.join(parent, 'app')
    File.binwrite(File.join(@record, 'layout'), ['APP', 'MYDB', @home, File.dirname(@data), account, ''].join("\0"))
    write_objects(parent => 'empty', account => 'tree')
    out, status = invoke('ok', '--check')
    assert status.success?, out
    assert_includes out, "仅在目录为空时移除：#{account}"
    out, status = invoke('ok', '--yes')
    assert status.success?, out
    assert_equal 'keep', File.read(File.join(account, '.backup'))
    assert File.directory?(File.join(parent, 'other'))
    refute File.exist?(@home)
    refute File.exist?(@record)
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
