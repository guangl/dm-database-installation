require_relative 'trace'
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
      if [[ $scenario == missing_user && -e $root/stops && $1 == passwd ]]; then return 2; fi
      if [[ $scenario == account_changed && -e $root/stops && $1 == passwd ]]; then
        echo 'dmdba:x:888:123::/home/dmdba:/bin/bash'
        return
      fi
      case $1 in
        passwd) echo 'dmdba:x:123:123::/home/dmdba:/bin/bash';;
        group)
          if [[ $scenario == other_member ]]; then echo 'dinstall:x:123:other'; else echo 'dinstall:x:123:'; fi ;;
      esac
    }
    id() { echo 123; }
    flock() { [[ $scenario != locked ]]; }
    runuser() { shift 3; "$@"; }
    systemctl() {
      case $1 in
        list-unit-files) echo 'DmServiceAPP.service enabled';;
        list-units) if [[ $scenario == shared || ( $scenario == new_service && -e $root/stops ) ]]; then echo 'DmServiceOTHER.service loaded'; fi;;
        show)
          case $3 in
            LoadState) if [[ -e $root/$4 ]]; then echo LoadState=loaded; else echo LoadState=not-found; return 4; fi;;
            ActiveState) if [[ $scenario == restarted ]]; then echo ActiveState=active; else echo ActiveState=inactive; fi;;
            ExecStart)
              if [[ $scenario == replaced_service && -e $root/stops ]]; then echo 'ExecStart={ path=/other/bin ; ... }'; return; fi
              echo "ExecStart={ path=${DM_INSTALL_DIR}/bin/${4%.service} ; ... }";;
            FragmentPath)
              if [[ $scenario == foreign ]]; then echo "FragmentPath=/unknown/$4"; else echo "FragmentPath=$root/$4"; fi ;;
          esac;;
        stop)
          echo "$2" >> "$root/stops"
          if [[ $scenario == changed ]]; then echo 'INSTANCE_NAME = OTHER' > "$DM_DATA_DIR/MYDB/dm.ini"; fi
          if [[ $scenario == replaced_file && $2 == DmServiceAPP.service ]]; then
            mv "$root/$2" "$root/previous"
            touch "$root/$2"
          fi
          if [[ $scenario == lost_backup ]]; then rm -f "$root/record/profile.tar"; fi
          [[ $scenario != stuck ]] ;;
        disable)
          echo "$2" >> "$root/disabled"
          if [[ $scenario == edit_on_disable ]]; then echo changed >> "$root/$2"; fi ;;
        daemon-reload) :;;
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
    @script = Trace.script(HOST, SCRIPT, 'uninstaller', shell).sub('EUID == 0', '1')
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

  def shell
    'bash'
  end

  def invoke(scenario, *args)
    env = {'root' => @root, 'DM_INSTALL_DIR' => @home, 'DM_DATA_DIR' => File.dirname(@data),
           'INSTANCE_NAME' => 'APP', 'DB_NAME' => 'MYDB', 'scenario' => scenario}
    %w[stat realpath rm rmdir mv].each do |name|
      env[name.upcase] = ENV.fetch('PATH').split(':').map { |dir| File.join(dir, "g#{name}") }.find { |p| File.executable?(p) } || name
    end
    env['MV'] = '/usr/bin/false' if scenario == 'move_failure'
    script = @script.sub('mv -fT', '"$MV" -fT')
    Open3.capture2e(env, shell, '-s', '--', *args, stdin_data: script)
  end

  def test_help_and_unknown_option
    out, status = invoke('ok', '--help')
    assert status.success?, out
    assert_includes out, '--yes'
    refute invoke('ok', '--force').last.success?
    refute File.exist?(File.join(@root, 'stops'))
  end

  def test_foreign_unit_and_shared_group_block_removal
    refute invoke('foreign', '--yes').last.success?
    FileUtils.touch(File.join(@record, 'remove-group'))
    out, status = invoke('other_member', '--yes')
    refute status.success?
    assert_includes out, '已有其他用户'
    refute File.exist?(File.join(@root, 'stops'))
  end

  def test_secondary_dependency_blocks_removal
    child = File.join(@record, 'APP.install')
    Dir.mkdir(child, 0700)
    Dir.children(@record).each { |name| File.rename(File.join(@record, name), File.join(child, name)) unless name == 'APP.install' }
    out, status = invoke('shared', '--yes')
    refute status.success?
    assert_includes out, '其他服务依赖'
    refute File.exist?(File.join(@root, 'stops'))
  end

  def test_truncated_layout_refused_before_stop
    File.binwrite(File.join(@record, 'layout'), "APP\0MYDB\0")
    write_objects
    out, status = invoke('ok', '--yes')
    refute status.success?
    assert_includes out, '布局不完整'
    refute File.exist?(File.join(@root, 'stops'))
  end

  def test_missing_account_home_refused_even_with_matching_checksums
    File.binwrite(File.join(@record, 'layout'), ['APP', 'MYDB', @home, File.dirname(@data), ''].join("\0"))
    write_objects
    output, status = invoke('ok', '--yes')
    refute status.success?
    assert_includes output, '安装布局不完整'
    refute File.exist?(File.join(@root, 'stops'))
    refute File.exist?(File.join(@record, 'removing'))
  end

  def test_unknown_object_type
    write_objects(File.join(@data, 'SYSTEM.DBF') => 'unknown')
    out, status = invoke('ok', '--yes')
    refute status.success?
    assert_includes out, '无法识别安装记录'
    refute File.exist?(File.join(@root, 'stops'))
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

  %w[account_changed missing_user new_service replaced_service replaced_file restarted].each do |scenario|
    define_method("test_recheck_#{scenario}") do
      output, status = invoke(scenario, '--yes')
      refute status.success?, output
      assert File.exist?(File.join(@root, 'stops')), output
      refute File.exist?(File.join(@root, 'disabled'))
      assert File.exist?(File.join(@root, 'DmServiceAPP.service'))
      assert File.exist?(File.join(@data, 'SYSTEM.DBF'))
    end
  end

  def test_unit_edited_during_disable_is_not_deleted
    out, status = invoke('edit_on_disable', '--yes')
    refute status.success?
    assert_includes out, '服务文件已改变'
    assert_equal "changed\n", File.read(File.join(@root, 'DmServiceAPP.service'))
    assert File.exist?(File.join(@data, 'SYSTEM.DBF'))
  end

  def test_secondary_requires_trusted_registry
    FileUtils.mv(@record, @record + '.original')
    other = File.join(@root, 'other')
    Dir.mkdir(other)
    FileUtils.mv(@record + '.original', File.join(other, 'APP.install'))
    File.symlink(other, @record)
    out, status = invoke('ok', '--yes')
    refute status.success?
    assert_includes out, '缺少可信的安装记录'
    refute File.exist?(File.join(@root, 'stops'))
    assert File.exist?(File.join(@data, 'SYSTEM.DBF'))
  end

  def test_truncated_uninstaller_does_not_stop_services
    @script = @script[0...@script.rindex('} </dev/null')]
    refute invoke('ok', '--yes').last.success?
    refute File.exist?(File.join(@root, 'stops'))
    assert File.exist?(File.join(@data, 'SYSTEM.DBF'))
  end

  def test_configuration_changed_during_stop
    refute invoke('changed', '--yes').last.success?
    refute File.exist?(File.join(@root, 'disabled'))
    assert File.exist?(File.join(@root, 'DmServiceAPP.service'))
    assert File.exist?(File.join(@root, 'DmAPService.service'))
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

  def test_ambiguous_instance_refused_before_stop
    ["INSTANCE_NAME = APP\ninstance_name = OTHER", "INSTANCE_NAME=APP\nINSTANCE_NAME=APP",
     "INSTANCE_NAME=A PP", "INSTANCE_NAME=APP=OTHER"].each do |config|
      File.write(File.join(@data, 'dm.ini'), config)
      refute invoke('ok', '--yes').last.success?, config
    end
    refute File.exist?(File.join(@root, 'stops'))
    assert File.exist?(File.join(@data, 'SYSTEM.DBF'))
  end

  def prepare_profile
    account = File.join(@root, 'user home')
    Dir.mkdir(account)
    @profile = File.join(account, '.bash_profile')
    File.write(@profile, 'original')
    @backup = File.join(@record, 'profile.tar')
    assert system('tar', '-C', account, '-cf', @backup, '.bash_profile')
    File.write(@profile, 'installed')
    File.write(File.join(@record, 'profile.sha256'), Digest::SHA256.file(@profile).hexdigest)
    FileUtils.touch(File.join(@record, 'restore-profile'))
    File.binwrite(File.join(@record, 'layout'), ['APP', 'MYDB', @home, File.dirname(@data), account, ''].join("\0"))
    write_objects(account => 'account-home')
  end

  def test_corrupt_legacy_backup_refused_before_stop
    prepare_profile
    File.write(@backup, 'damaged')
    %w[--check --yes].each { |option| refute invoke('ok', option).last.success? }
    refute File.exist?(File.join(@root, 'stops'))
    assert_equal 'installed', File.read(@profile)
  end

  def test_backup_lost_during_stop
    prepare_profile
    refute invoke('lost_backup', '--yes').last.success?
    refute File.exist?(File.join(@root, 'disabled'))
    assert_equal 'installed', File.read(@profile)
  end

  def test_failed_replace_and_manual_recovery
    prepare_profile
    refute invoke('move_failure', '--yes').last.success?
    assert_equal 'installed', File.read(@profile)
    assert_empty Dir.glob(File.join(File.dirname(@profile), '.dm8-profile.*'))
    File.write(@profile, 'manual edits')
    %w[--check --yes].each { |option| refute invoke('ok', option).last.success? }
    assert_equal 'manual edits', File.read(@profile)
    assert File.exist?(File.join(@data, 'SYSTEM.DBF'))
    File.write(@profile, 'installed')
    out, status = invoke('ok', '--yes')
    assert status.success?, out
    assert_equal 'original', File.read(@profile)
  end

  def test_retry_after_profile_replaced
    prepare_profile
    FileUtils.touch(File.join(@record, 'restoring-profile'))
    File.write(@profile, 'original')
    out, status = invoke('move_failure', '--yes')
    assert status.success?, out
    assert_equal 'original', File.read(@profile)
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
  def shell
    'zsh'
  end
end
