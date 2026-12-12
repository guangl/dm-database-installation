require_relative 'trace'
require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require_relative '../scripts/sync_catalog'
require 'digest'
require 'open3'
require 'rexml/document'
require 'timeout'

class InstallerTest < Minitest::Test
  SCRIPT = File.read(File.expand_path('../install-dameng-dm8-standalone-linux.sh', __dir__))
  HOST = File.read(File.join(__dir__, 'host.sh'))
  MEDIA = File.join(__dir__, 'media.sh')
  BUILD_DIR = Dir.mktmpdir
  Minitest.after_run { FileUtils.remove_entry(BUILD_DIR) }
  # The simulated server only sees the base commands used by the shell installer.
  SERVER_PATH = File.join(BUILD_DIR, 'bin')
  Dir.mkdir(SERVER_PATH)
  %w[bash zsh awk cat chmod cp cut date dirname env grep head ln mkdir mktemp mv rm rmdir sed sleep touch tr wc tar].each do |tool|
    names = tool == 'mv' ? %w[gmv mv] : [tool]
    src = names.flat_map { |name| ENV.fetch('PATH').split(':').map { |dir| File.join(dir, name) } }
               .find { |p| File.executable?(p) }
    File.symlink(src, File.join(SERVER_PATH, tool))
  end
  def self.system_tool(name)
    ENV.fetch('PATH').split(':').map { |dir| File.join(dir, name) }.find { |p| File.executable?(p) } || raise("Missing #{name}")
  end
  SYSTEM_UNZIP = system_tool('unzip')
  SYSTEM_SHA256SUM = system_tool('sha256sum')
  PATHS = {

    '/proc/self/mountinfo' => 'mountinfo', '/sys/class/block/' => 'block/', '/var/log/dm8-install-' => 'dm8-install-log-', '/etc/os-release' => 'os-release',
    '/run/systemd/system' => '.', '/proc/meminfo' => 'meminfo',
    '/root/dm8-initial-passwords' => 'passwords', '/run/lock' => '.', '/var/lib/dm8-standalone-install' => 'record', '/tmp/hsperfdata_dmdba' => 'javatmp',
    '/etc/dm_svc.conf' => 'svc.conf', '/run/dm8-install.' => 'dm8-install.',
    '/var/mail/dmdba' => 'mailbox', '/var/spool/mail/dmdba' => 'spool',
    '/etc/kylin-release' => 'kylin-release'
  }.freeze
  SUCCESS = %w[force_resources success auto_adj_enabled charset_gb18030 iso online online_bin online_direct_iso online_direct_bin
               online_debian online_arch online_arch_rh7 online_debian_centos online_no_hash online_debian_missing_unzip online_centos_missing_unzip online_arch_missing_unzip missing_commands].freeze
  VALID_CHECKS = %w[check check_loop split_ok online_check online_api_check].freeze
  CHECKS = (VALID_CHECKS + %w[check_busy check_record check_service split_low online_check_oversize online_check_conflict
                              check_missing_commands check_missing_mount online_check_missing_unzip]).freeze
  FAILURES = %w[force_wrong_os invalid_charset wrong_os wrong_cpu low_cpu low_memory low_disk media_failure home_failure wrong_init_name wrong_init_port
                sql_failure osauth_denied stuck rollback_unit rollback_mount rollback_replaced iso_failure online_bad_hash online_package_failure online_two_payloads online_unmatched truncated_pipe].freeze

  def environment
    low_memory = %w[low_memory force_resources].include?(@scenario)
    FileUtils.touch('mountinfo')
    File.write('meminfo', "MemAvailable: #{low_memory ? 1048575 : 1048576} kB\n")
    File.write('os-release', "ID=centos\nVERSION_ID=7\n")
    env = {
      'PATH' => "#{File.join(@root, 'bin')}:#{SERVER_PATH}", 'SYSTEM_UNZIP' => SYSTEM_UNZIP,
      'SYSTEM_SHA256SUM' => SYSTEM_SHA256SUM, 'LC_ALL' => 'C', 'ROOT' => @root, 'DM_PATH' => @home,
      'DM_INSTALL_TMPDIR' => @root, 'SCENARIO' => @success ? 'success' : @scenario,
      'DM_MEDIA_NAME' => "dm8_20240116_x86_rh#{@scenario.end_with?('wrong_os') ? 8 : 7}_64.iso",
      'TEST_CPU' => @scenario == 'wrong_cpu' ? 'aarch64' : 'x86_64',
      'TEST_CORES' => %w[low_cpu force_resources].include?(@scenario) ? '1' : '2',
      'TEST_FREE' => (17 * 1024**2 - (%w[low_disk force_resources].include?(@scenario) ? 1 : 0)).to_s
    }
    Dir.mkdir('bin')
    unless %w[online_debian_missing_unzip online_centos_missing_unzip online_arch_missing_unzip online_check_missing_unzip online_package_failure].include?(@scenario)
      File.symlink(SYSTEM_UNZIP, 'bin/unzip')
    end
    unless %w[missing_commands check_missing_commands].include?(@scenario)
      File.symlink(SYSTEM_SHA256SUM, 'bin/sha256sum')
    end
    env['AUTO_ADJ_PARA'] = '1' if @scenario == 'auto_adj_enabled'
    env['CHARSET'] = '0' if @scenario == 'charset_gb18030'
    env['CHARSET'] = '2' if @scenario == 'invalid_charset'
    %w[od stat rm rmdir realpath mktemp].each do |tool|
      env["GNU_#{tool.upcase}"] = ["g#{tool}", tool].flat_map do |name|
        ENV.fetch('PATH').split(':').map { |dir| File.join(dir, name) }
      end.find { |path| File.executable?(path) } || raise("Missing #{tool}")
    end
    if @scenario.start_with?('split')
      Dir.mkdir('tmpfs')
      Dir.mkdir('datafs')
      env.merge!('DM_INSTALL_TMPDIR' => File.join(@root, 'tmpfs'), 'DM_DATA_DIR' => File.join(@root, 'datafs/new'),
                 'TEST_DATA_FREE' => (10240 * 1024 - (@scenario == 'split_low' ? 1 : 0)).to_s)
    end
    env
  end

  def prepare_media(env)
    FileUtils.cp(MEDIA, 'DMInstall.bin')
    File.chmod(0755, 'DMInstall.bin')
    return 'DMInstall.bin' unless @online || @scenario.start_with?('iso') || @scenario == 'check_missing_mount'
    File.write('os-release', "ID=arch\n") if @scenario.start_with?('online_arch')
    File.write('os-release', "ID=debian\nVERSION_ID=13\n") if @scenario.start_with?('online_debian')
    rh = %w[online_debian online_debian_missing_unzip online_arch_rh7].include?(@scenario)
    image = "dm8_20261109_x86_#{rh ? 'rh7' : 'CentOS7'}_64.iso"
    File.binwrite(image, "\0" * 32769 + 'CD001')
    env['TEST_FREE'] = (20 * 1024**2).to_s
    return image unless @online

    payload = @scenario.end_with?('_bin') ? 'DMInstall.bin' : image
    if @scenario.start_with?('online_direct')
      FileUtils.cp(payload, 'archive')
      package = payload
    else
      sum = "#{payload}_sha256.txt"
      File.write(sum, @scenario == 'online_bad_hash' ? '0' * 64 : Digest::SHA256.file(payload).hexdigest)
      members = [payload]
      members << sum unless @scenario == 'online_no_hash'
      members << 'DMInstall.bin' if @scenario == 'online_two_payloads'
      system('zip', '-q', 'archive.zip', *members) || raise('zip failed')
      File.rename('archive.zip', 'archive')
      package = image.sub(/\.iso$/, '.zip')
    end
    File.write('os-release', "ID=centos\nVERSION_ID=8\n") if @scenario == 'online_unmatched'
    row = {cpu: 'X86', os_release: {id: rh ? 'rhel' : 'centos', version_id: '7', service_pack: ''},
           url: "https://download.dameng.com/eco/adapter/DM8/202611/#{package}"}
    File.write('catalog', Catalog.linux_index([row]))
    nil
  end

  def verify_result(status, stdout, stderr)
    assert_equal @success || VALID_CHECKS.include?(@scenario), status.success?, stderr
    case @scenario
    when 'missing_commands', 'check_missing_commands'
      assert_includes stderr, '缺少命令 ss（软件包 iproute）'
      assert_includes stderr, '缺少命令 flock（软件包 util-linux）'
      assert_includes stderr, '缺少命令 sha256sum（软件包 coreutils）'
    when 'check_missing_mount'
      assert_includes stderr, '缺少命令 mount（软件包 util-linux）'
      assert_includes stderr, '缺少命令 umount（软件包 util-linux）'
    when 'online_check_conflict', 'online_check_oversize'
      assert_includes stderr, '无法核实官方介质大小'
    when 'online_check_missing_unzip'
      assert_includes stderr, '缺少命令 unzip（软件包 unzip）'
    end
    assert_includes stderr, 'TCP 5236 已被占用' if @scenario == 'check_busy'
    assert_includes stderr, '已有安装记录' if @scenario == 'check_record'
    assert_includes stderr, '服务已存在：DmAPService.service' if @scenario == 'check_service'
    assert_includes stderr, 'CHARSET 仅支持 0（GB18030）或 1（UTF-8）' if @scenario == 'invalid_charset'
    assert_includes stderr, '未能确认操作系统认证会话' if @scenario == 'osauth_denied'
    assert_equal 2, stderr.scan('已按 --force 继续').size if @scenario == 'force_resources'
    assert_equal @success ? 1 : 0, stderr.scan('【安装完成】本实例仅供开发和联调，禁止用于生产环境。').size
    assert stderr.rstrip.end_with?('验证备份恢复及故障切换方案。') if @success
    logs = Dir.glob('dm8-install-log-*.log')
    assert_equal @checking || @scenario == 'truncated_pipe' ? 0 : 1, logs.size
    logs.each do |log|
      assert_equal 0600, File.stat(log).mode & 0777
      output = File.read(log)
      assert_includes output, '本脚本仅适用于开发环境'
      assert_equal @success, output.include?('SYSDBA=')
      if @success
        assert_includes output, 'vendor-install-detail'
        vendor_tmp = File.read('vendor-tmp-used').chomp
        assert_match(%r{/dm8-media\.[^/]+/installer\z}, vendor_tmp)
        assert_equal File.read('vendor-tmp-owner').chomp, vendor_tmp
        refute File.exist?(vendor_tmp)
        refute_includes stdout + stderr, 'vendor-install-detail'
        assert_includes stderr, '正在注册并启动'
        assert_includes stderr, 'disql /@localhost:5236 as sysdba'
        cmd = 'source "$1"; printf "%s\n" "$DM_HOME" "$(command -v disql)" "${LD_LIBRARY_PATH%%:*}"'
        paths, status = Open3.capture2({'HOME' => File.join(@root, 'dmdba')}, 'bash', '-c', cmd, 'bash', 'dmdba/.bash_profile')
        assert status.success?
        assert_equal [@home, File.join(@home, 'bin/disql'), File.join(@home, 'bin')], paths.lines.map(&:chomp)
        File.readlines('passwords', chomp: true).each do |line|
          assert_includes output.lines.map(&:chomp), line
          refute_includes stdout + stderr, line.split('=', 2).last
        end
      end
    end
    rollback_blocked = %w[stuck rollback_unit rollback_mount rollback_replaced].include?(@scenario)
    if rollback_blocked
      assert_includes stderr, '回退未完成'
      installed_home = @scenario == 'rollback_replaced' ? "#{@home}.original" : @home
      assert File.exist?(File.join(installed_home, 'data/DAMENG/dm.ini'))
      assert File.exist?('user')
      if @scenario == 'rollback_replaced'
        assert_equal "keep\n", File.read(File.join(@home, 'other'))
      elsif @scenario == 'rollback_mount'
        assert_includes File.read(logs.first), '目录含有挂载'
      else
        assert File.exist?('DmServiceDMSERVER.service')
        assert File.exist?('DmAPService.service')
      end
    end
    if @success || rollback_blocked
      assert_equal 0600, File.stat('passwords').mode & 0777
      assert_equal 'N', REXML::Document.new(File.read('observed.xml')).root.elements['INIT_DB'].text
      params = File.readlines('observed.ctl', chomp: true).grep(/=/).map { |line| line.split('=', 2) }.to_h
      assert_equal(@external_data || File.join(@home, 'data'), params.fetch('SYSTEM_PATH'))
      assert_equal(@scenario == 'charset_gb18030' ? '0' : '1', params.fetch('CHARSET'))
      assert_equal(@scenario == 'auto_adj_enabled' ? '1' : '0', params.fetch('AUTO_ADJ_PARA'))
      %w[PAGE_SIZE EXTENT_SIZE].each { |key| assert_equal '32', params.fetch(key) }
      refute_equal params.fetch('SYSDBA_PWD'), params.fetch('SYSAUDITOR_PWD')
    else
      if @scenario.start_with?('wrong_init')
        assert_includes stderr, @scenario == 'wrong_init_port' ? 'PORT_NUM' : 'INSTANCE_NAME'
        refute File.exist?('registered')
      end
      if @scenario == 'home_failure'
        assert File.file?('dmdba/backup.sql'), '回退误删了新账户主目录中的文件'
        refute File.exist?(@home)
      end
      %w[passwords user group auth-member auth-group dmdba svc.conf DmAPService.service DmServiceDMSERVER.service].each do |name|
        next if @scenario == 'home_failure' && name == 'dmdba'
        refute File.exist?(name), name
      end
      if %w[media_failure home_failure wrong_init_name wrong_init_port sql_failure iso_failure].include?(@scenario)
        assert File.exist?('observed.xml')
      elsif !%w[online_bad_hash online_package_failure online_two_payloads].include?(@scenario)
        refute File.exist?('lock')
      end
    end
    case @scenario
    when 'online_debian_missing_unzip'
      assert_equal "apt install -y unzip\n", File.read('package-manager')
    when 'online_centos_missing_unzip', 'online_package_failure'
      assert_equal "yum install -y unzip\n", File.read('package-manager')
    when 'online_arch_missing_unzip'
      assert_equal "pacman -S --needed --noconfirm unzip\n", File.read('package-manager')
    when 'missing_commands'
      assert_equal "yum install -y iproute util-linux coreutils\n", File.read('package-manager')
    else
      refute File.exist?('package-manager')
    end
    assert_empty Dir.glob('{dm8-install.*,dm8-media.*,mounted}')
  end

  def exercise(shell)
    @shell = shell
    @success = SUCCESS.include?(@scenario)
    @checking = CHECKS.include?(@scenario)
    @online = @scenario.start_with?('online')
    @root = File.realpath('.')
    @home = File.join(@root, 'dmdba/dmdbms')
    Dir.mkdir('record') if @scenario == 'check_record'
    env = environment
    env['DM_DATA_DIR'] = @external_data if @external_data
    if @scenario == 'rollback_mount'
      File.write('mountinfo', "10 1 8:1 / #{@home}/mounted rw - ext4 /dev/x rw\n")
    end
    media = prepare_media(env)
    host = HOST.dup
    if @scenario == 'check_loop'
      FileUtils.mkdir_p('block/loop7/loop')
      File.write('block/loop7/loop/backing_file', "/opt/local media/#{env.delete('DM_MEDIA_NAME')}\n")
      host << "\nfindmnt() { echo /dev/loop7; }\n"
    end
    case @scenario
    when 'missing_commands', 'check_missing_commands'
      host << "\nunset -f ss flock curl\n"
    when 'check_missing_mount'
      host << "\nunset -f mount umount\n"
    end
    entry = Trace.script(host, SCRIPT, 'installer', shell).gsub(Regexp.union(PATHS.keys)) { |path| File.join(@root, PATHS.fetch(path)) }
    entry = entry.gsub('(( EUID == 0 ))', 'true').sub('  PATH="$PATH:/usr/sbin:/sbin"', '  :')
    entry = entry.sub('== 0:700', "== #{Process.uid}:700")
    File.write('test-entry', entry)
    args = []
    args << '--force' if @scenario.start_with?('force_')
    args << '--check' if @checking
    args << File.join(@root, media) if media
    piped = %w[online online_check truncated_pipe].include?(@scenario)
    entry = entry[0...entry.rindex('} </dev/null')] if @scenario == 'truncated_pipe'
    command = [shell, *(piped ? %w[-s --] : ['test-entry']), *args]
    stdout, stderr, status = Timeout.timeout(15) do
      Open3.capture3(env, *command, stdin_data: piped ? entry : '', unsetenv_others: true)
    end
    verify_result(status, stdout, stderr)
    env
  end

  def uninstall(env, option)
    script = File.read(File.expand_path('../uninstall-dameng-dm8-standalone-linux.sh', __dir__))
    script = script.gsub(Regexp.union(PATHS.keys)) { |path| File.join(@root, PATHS.fetch(path)) }
                   .sub('(( EUID == 0 ))', 'true')
                   .sub("== 0:700", "== #{Process.uid}:700")
                   .sub('/usr/lib/systemd/system/$name', '$ROOT/$name')
    systemd = <<~'SH'
      systemctl() {
        [[ $1 == show ]] || return 0
        case $3 in
          LoadState) if [[ -e $ROOT/$4 ]]; then echo LoadState=loaded; else echo LoadState=not-found; return 4; fi;;
          ActiveState) echo ActiveState=inactive;;
          FragmentPath) echo "FragmentPath=$ROOT/$4";;
          ExecStart) echo "ExecStart={ path=$DM_PATH/bin/${4%.service} ; ... }";;
        esac
      }
    SH
    File.write('test-uninstall', Trace.script(HOST + "\n" + systemd, script, 'uninstaller', @shell))
    Open3.capture2e(env, @shell, 'test-uninstall', option, unsetenv_others: true)
  end

  %w[bash zsh].each do |shell|
    define_method("test_secondary_preflight_#{shell}") do
      Dir.mktmpdir do |dir|
        Dir.chdir(dir) do
          @scenario = 'success'
          first = exercise(shell)
          second = first.merge('DM_INSTALL_DIR' => File.join(@root, 'second'), 'INSTANCE_NAME' => 'SECOND', 'PORT_NUM' => '5528')
          command = [shell, 'test-entry', '--check', File.join(@root, 'DMInstall.bin')]
          ini = File.join(@home, 'data/DAMENG/dm.ini')
          original = File.read(ini)
          ["", "PORT_NUM=bad", "PORT_NUM=65536", "PORT_NUM=5236\nPORT_NUM=5528"].each do |ports|
            File.write(ini, "INSTANCE_NAME=DMSERVER\n#{ports}\n")
            out, status = Open3.capture2e(second, *command, unsetenv_others: true)
            refute status.success?, ports
            assert_includes out, 'PORT_NUM'
          end
          File.write(ini, original)
          File.write('passwords-SECOND', 'keep')
          out, status = Open3.capture2e(second, *command, unsetenv_others: true)
          refute status.success?
          assert_includes out, 'passwords-SECOND'
          File.unlink('passwords-SECOND')
          File.unlink('user')
          out, status = Open3.capture2e(second, *command, unsetenv_others: true)
          refute status.success?
          assert_includes out, 'dmdba'
          refute File.exist?('record/SECOND.install')
        end
      end
    end

    define_method("test_coexisting_installs_#{shell}") do
      Dir.mktmpdir do |dir|
        Dir.chdir(dir) do
          @scenario = 'success'
          FileUtils.touch('mountinfo')
          first = exercise(shell)
          second_home = File.join(@root, 'version two')
          second = first.merge('DM_PATH' => second_home, 'DM_INSTALL_DIR' => second_home,
                               'INSTANCE_NAME' => 'SECOND', 'PORT_NUM' => '5528')
          original_profile = File.binread('dmdba/.bash_profile')
          command = [shell, 'test-entry', File.join(@root, 'DMInstall.bin')]
          # An empty directory already belongs to the caller, even during --check.
          existing = File.join(@root, 'existing')
          Dir.mkdir(existing)
          %w[DM_INSTALL_DIR DM_DATA_DIR].each do |key|
            out, status = Open3.capture2e(second.merge(key => existing), shell, 'test-entry', '--check', command.last)
            refute status.success?
            assert_includes out, '路径已存在'
          end
          overlap = File.join(@home, 'nested')
          out, status = Open3.capture2e(second.merge('DM_INSTALL_DIR' => overlap), *command)
          refute status.success?
          assert_includes out, '目标目录与已有实例重叠'
          refute File.exist?(overlap)
          out, status = Open3.capture2e(second.merge('PORT_NUM' => '5236'), *command)
          refute status.success?
          assert_includes out, '已分配'
          out, status = Open3.capture2e(second, *command)
          assert status.success?, out
          assert File.exist?(File.join(second_home, 'data/DAMENG/dm.ini'))
          assert_equal original_profile, File.binread('dmdba/.bash_profile')
          out, status = Open3.capture2e('bash', '-c', 'source "$1"; command -v disql', 'bash', File.join(second_home, 'dm8-env.sh'))
          assert status.success?, out
          assert_equal File.join(second_home, 'bin/disql'), out.chomp
          assert File.exist?('passwords-SECOND')
          out, status = uninstall(first, '--yes')
          refute status.success?
          assert_includes out, 'SECOND'
          out, status = uninstall(second, '--yes')
          assert status.success?, out
          refute File.exist?(second_home)
          refute File.exist?('passwords-SECOND')
          assert File.exist?('DmServiceDMSERVER.service')
          assert File.exist?('DmAPService.service')
          assert File.exist?(File.join(@home, 'data/DAMENG/dm.ini'))
          out, status = uninstall(first, '--yes')
          assert status.success?, out
        end
      end
    end
  end

  %w[new existing new_with_files].product(%w[bash zsh]).each do |account, shell|
    define_method("test_roundtrip_#{account}_#{shell}") do
      Dir.mktmpdir do |dir|
        Dir.chdir(dir) do
          @scenario = 'success'
          if account == 'existing'
            FileUtils.mkdir_p('dmdba')
            File.write('dmdba/.bash_profile', "# original\n")
            FileUtils.touch(%w[user group auth-group dmdba/keep])
            @external_data = File.join(File.realpath('.'), 'new parent/data')
          end
          FileUtils.touch('mountinfo')
          env = exercise(shell)
          if account == 'existing'
            FileUtils.touch('record/remove-user')
            out, status = uninstall(env, '--yes')
            refute status.success?
            assert_includes out, '安装记录校验失败'
            assert File.exist?('DmServiceDMSERVER.service')
            File.unlink('record/remove-user')
            backup = File.binread('record/profile.tar')
            File.unlink('record/profile.tar')
            out, status = uninstall(env, '--check')
            refute status.success?
            assert_includes out, '安装记录校验失败'
            File.binwrite('record/profile.tar', backup)
          end
          if account == 'new_with_files'
            File.write('dmdba/backup.sql', 'keep')
            File.unlink('record/remove-group')
            out, status = uninstall(env, '--yes')
            refute status.success?
            assert_includes out, '安装记录校验失败'
            assert File.exist?('DmServiceDMSERVER.service')
            FileUtils.touch('record/remove-group')
          end
          out, status = uninstall(env, '--check')
          assert status.success?, out
          assert File.exist?('passwords')
          out, status = uninstall(env, '--yes')
          assert status.success?, out
          %w[passwords auth-member svc.conf record DmServiceDMSERVER.service DmAPService.service javatmp new\ parent].each do |path|
            refute File.exist?(path), path
          end
          assert_empty Dir.glob('dm8-install-log-*')
          assert File.exist?('DMInstall.bin')
          assert_equal account == 'existing', File.exist?('auth-group')
          if account == 'existing'
            assert_equal "# original\n", File.read('dmdba/.bash_profile')
            %w[group user dmdba/keep].each { |path| assert File.exist?(path) }
            refute File.exist?(@home)
          elsif account == 'new_with_files'
            assert_equal 'keep', File.read('dmdba/backup.sql')
            refute File.exist?('dmdba/.bash_profile')
            refute File.exist?(@home)
          else
            %w[group user dmdba].each { |path| refute File.exist?(path) }
          end
        end
      end
    end
  end

  %w[bash zsh].product(SUCCESS + CHECKS + FAILURES).each do |shell, scenario|
    define_method("test_#{shell}_#{scenario}") do
      @scenario = scenario
      Dir.mktmpdir { |dir| Dir.chdir(dir) { exercise(shell) } }
    end
  end
end
