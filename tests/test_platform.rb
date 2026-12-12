require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'open3'
require_relative 'trace'

class PlatformTest < Minitest::Test
  # Fail closed if the CLI entry point moves. Tests load only the definitions.
  SOURCE = File.read(File.expand_path('../install-dameng-dm8-standalone-linux.sh', __dir__))
               .match(/\A.*?(?=\n\{\n  trap 'on_exit)/m)[0]
               .gsub('/etc/kylin-release', 'kylin-release').gsub('/proc/$$/exe', 'reference').gsub('/proc/self/mountinfo', '/dev/null')
  HOST = <<~'SH'
    uname() { case $1 in -m) echo "$CPU";; -s) echo Linux;; -r) echo test;; esac; }
    lscpu() { echo "$MODEL"; }
    getconf() { echo 64; }
    curl() { printf '%s\t%s\t%s\n' "$PRODUCT" "$LABEL" "$URL"; }
    systemctl() { return 1; }
    ss() { return 1; }
    sleep() { :; }
    od() { command "$OD" "$@"; }
    stat() { echo new-id; }
    realpath() { echo "$3"; }
  SH

  def run_script(body, env = {}, success: true)
    od = ENV.fetch('PATH').split(':').map { |dir| File.join(dir, 'god') }.find { |p| File.executable?(p) }
    input = Trace.script(HOST, SOURCE, 'installer') + "\n" + body
    out, status = Open3.capture2e({'PATH' => ENV.fetch('PATH'), 'OD' => od || 'od'}.merge(env),
                                 'bash', '-s', stdin_data: input, unsetenv_others: true)
    assert_equal success, status.success?, out
    out
  end

  def setup
    @dir = Dir.mktmpdir
    @previous = Dir.pwd
    Dir.chdir(@dir)
  end

  def teardown
    Dir.chdir(@previous)
    FileUtils.remove_entry(@dir)
  end

  [
    %w[rhel 9 x86_64 Intel X86 rhel9 x86_rh9],
    %w[ubuntu 22.04 x86_64 Intel X86 ubuntu22 x86_ubuntu22],
    %w[uos 20 aarch64 Phytium2000 飞腾2000 uos20 ftarm2000_uos20],
    %w[openeuler 22.03 aarch64 Phytium2000 飞腾2000 openeuler22.03 ftarm_openeuler22.03],
    %w[kylin 10 aarch64 Kunpeng920 鲲鹏920 kylin10sp3 hwarm920_kylin10_sp3],
    %w[kylin 10 aarch64 Kunpeng920 鲲鹏920 kylin10sp3 hwarm_kylin10_sp3],
    %w[kylin 10 loongarch64 3A5000 龙芯5000 kylin10sp3 loongarch5000_kylin10_sp3]
  ].each do |os, version, cpu, model, product, label, tag|
    define_method("test_catalog_#{tag.tr('.', '_')}") do
      File.write('kylin-release', "V10 SP3\n") if os == 'kylin'
      url = "https://download.dameng.com/eco/adapter/DM8/dm8_20261109_#{tag}_64.zip"
      env = {'os_id' => os, 'version' => version, 'major' => version.split('.').first, 'CPU' => cpu,
             'MODEL' => model, 'PRODUCT' => product, 'LABEL' => label, 'URL' => url}
      out = run_script(<<~'SH', env)
        os_info=''
        select_package_manager
        detect_platform
        url=$(resolve_download)
        image=${url##*/}
        media_type=zip
        check_media_platform
        echo "$url $util_core_package"
      SH
      assert_includes out, url
      assert_includes out, 'util-linux-core' if os == 'rhel'
    end
  end

  def test_unsupported_platforms
    out = run_script('os_id=unknown; version=1; detect_platform', {'CPU' => 'x86_64'}, success: false)
    assert_includes out, '匹配规则'
    assert_includes run_script('os_id=unknown; version=1; select_package_manager', {}, success: false), '匹配规则'
    assert_includes run_script('os_id=rhel; version=9; major=9; detect_platform', {'CPU' => 'bad'}, success: false), 'bad'
    assert_includes run_script('cpu=aarch64; resolve_download', {'MODEL' => 'unknown'}, success: false), 'CPU'
    out = run_script("util_core_package=util-linux; cpu=aarch64; url=''; major=7; platform=rh7; os_id=rhel; image=dm8_20260101_hwarm99_rh7_64.iso; check_media_platform",
                     {'MODEL' => 'unknown'}, success: false)
    assert_includes out, '无法核实'
  end

  def test_unexpected_download_format
    env = {'PRODUCT' => 'X86', 'LABEL' => 'rhel9',
           'URL' => 'https://download.dameng.com/eco/adapter/DM8/other.tgz'}
    out = run_script('os_id=rhel; major=9; cpu=x86_64; select_media', env, success: false)
    assert_includes out, '未知的官方介质格式'
  end

  def test_rollback_keeps_account_when_directory_cleanup_fails
    Dir.mkdir('parent')
    out = run_script(<<~'SH', {}, success: false)
      begin_install
      rm() { echo 'cleanup failed'; return 1; }
      userdel() { echo 'unexpected userdel'; }
      made_user=1
      owned_dirs=("new-id $PWD/parent")
      rollback_install 0
    SH
    assert_includes out, 'cleanup failed'
    refute_includes out, 'unexpected userdel'
    assert File.directory?('parent')
  end

  def test_log_size_and_end_of_options
    assert_includes run_script('parse_args --check -- -file; LOG_SIZE=256; validate_settings -file; echo "$option_count"'), '2'
    assert_includes run_script('LOG_SIZE=8193; validate_settings', {}, success: false), 'LOG_SIZE'
    assert_includes run_script('parse_args --bad', {}, success: false), '未知选项'
  end

  def test_elf_compatibility
    elf = "\x7fELF\x02\x01" + "\0" * 12 + "\x3e\0"
    File.binwrite('reference', elf)
    File.binwrite('binary', elf)
    File.chmod(0755, 'binary')
    run_script('media=binary; check_binary')
    File.binwrite('binary', elf[0...18] + "\xb7\0")
    assert_includes run_script('media=binary; check_binary', {}, success: false), 'ELF'
    File.write('binary', 'unknown')
    assert_includes run_script('media=binary; check_binary', {}, success: false), '不是可识别'
  end

  def test_rollback_preserves_replaced_tree_and_nonempty_parents
    Dir.mkdir('parent')
    File.write('parent/keep', 'data')
    out = run_script(<<~'SH')
      begin_install
      parent_dirs=("new-id $PWD/parent")
      rmdir() { [[ $1 == --ignore-fail-on-non-empty && -f $3/keep ]]; }
      rollback_install 0
    SH
    assert_includes out, '保留非空目录'
    assert_equal 'data', File.read('parent/keep')
    out = run_script(<<~'SH', {}, success: false)
      begin_install
      owned_dirs=("old-id $PWD/parent")
      rollback_install 0
    SH
    assert_includes out, '对象已改变'
    assert_equal 'data', File.read('parent/keep')
  end

  def test_failed_unmount_keeps_media_directory
    Dir.mkdir('image')
    out = run_script(<<~'SH', {}, success: false)
      mountpoint() { return 0; }
      umount() { return 1; }
      media_dir=image
      mount_attempted=1
      config=''
      cleanup_temporary_files
    SH
    assert_includes out, '卸载失败'
    assert File.directory?('image')
  end

  def test_service_timeout_and_unavailable_checks
    out = run_script('unit=test; home=/test; wait_for_service', {}, success: false)
    assert_includes out, '60 秒'
    assert_includes run_script('check_only=0; incomplete_check test', {}, success: false), '无法检查'
  end
end
