# frozen_string_literal: true

require_relative 'support/simulated_host'
require_relative '../scripts/sync_catalog'
require 'rexml/document'
require 'timeout'

class InstallerTest < Minitest::Test
  MEDIA = File.join(__dir__, 'media.sh')
  INSTALLS = %w[
    force_resources success auto_adj_enabled charset_gb18030 iso online online_bin online_direct_iso
    online_direct_bin online_debian online_arch online_arch_rh7 online_debian_centos online_no_hash
    online_debian_missing_unzip online_centos_missing_unzip online_arch_missing_unzip missing_commands
  ].freeze
  CHECKS = %w[check split_ok online_check online_api_check].freeze
  REJECTED_CHECKS = %w[
    check_busy check_record check_service split_low check_missing_commands check_missing_mount online_check_missing_unzip
  ].freeze
  FAILURES = %w[
    force_wrong_os invalid_charset wrong_os wrong_cpu low_cpu low_memory low_disk media_failure sql_failure
    osauth_denied stuck iso_failure online_bad_hash online_package_failure online_two_payloads online_unmatched truncated_pipe
  ].freeze
  PACKAGES = {
    'online_debian_missing_unzip' => 'apt install -y unzip',
    'online_centos_missing_unzip' => 'yum install -y unzip',
    'online_package_failure' => 'yum install -y unzip',
    'online_arch_missing_unzip' => 'pacman -S --needed --noconfirm unzip',
    'missing_commands' => 'yum install -y iproute util-linux coreutils'
  }.freeze

  def in_host
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        @root = File.realpath('.')
        @home = File.join(@root, 'dmdba/dmdbms')
        FileUtils.touch('mountinfo')
        yield
      end
    end
  end

  def environment
    missing = []
    missing << 'sha256sum' if @scenario.end_with?('missing_commands')
    missing << 'unzip' if @scenario.end_with?('missing_unzip') || @scenario == 'online_package_failure'
    env = SimulatedHost.environment(@root, @home, @installed ? 'success' : @scenario, missing: missing)
    low_memory = %w[low_memory force_resources].include?(@scenario)
    File.write('meminfo', "MemAvailable: #{low_memory ? 1048575 : 1048576} kB\n")
    File.write('os-release', "ID=centos\nVERSION_ID=7\n")
    Dir.mkdir('record') if @scenario == 'check_record'
    env.merge!(
      'DM_INSTALL_TMPDIR' => @root,
      'DM_MEDIA_NAME' => "dm8_20240116_x86_rh#{@scenario.end_with?('wrong_os') ? 8 : 7}_64.iso",
      'TEST_CPU' => @scenario == 'wrong_cpu' ? 'aarch64' : 'x86_64',
      'TEST_CORES' => %w[low_cpu force_resources].include?(@scenario) ? '1' : '2',
      'TEST_FREE' => (17 * 1024**2 - (%w[low_disk force_resources].include?(@scenario) ? 1 : 0)).to_s
    )
    env['AUTO_ADJ_PARA'] = '1' if @scenario == 'auto_adj_enabled'
    env['CHARSET'] = '0' if @scenario == 'charset_gb18030'
    env['CHARSET'] = '2' if @scenario == 'invalid_charset'
    env['DM_DATA_DIR'] = @external_data if @external_data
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

    package = prepare_archive(image)
    File.write('os-release', "ID=centos\nVERSION_ID=8\n") if @scenario == 'online_unmatched'
    row = {cpu: 'X86', os_release: {id: rh ? 'rhel' : 'centos', version_id: '7', service_pack: ''},
           url: "https://download.dameng.com/eco/adapter/DM8/202611/#{package}"}
    File.write('catalog', Catalog.linux_index([row]))
    nil
  end

  def prepare_archive(image)
    payload = @scenario.end_with?('_bin') ? 'DMInstall.bin' : image
    if @scenario.start_with?('online_direct')
      FileUtils.cp(payload, 'archive')
      return payload
    end

    sum = "#{payload}_sha256.txt"
    File.write(sum, @scenario == 'online_bad_hash' ? '0' * 64 : Digest::SHA256.file(payload).hexdigest)
    members = [payload]
    members << sum unless @scenario == 'online_no_hash'
    members << 'DMInstall.bin' if @scenario == 'online_two_payloads'
    system('zip', '-q', 'archive.zip', *members) || raise('zip failed')
    File.rename('archive.zip', 'archive')
    image.sub(/\.iso$/, '.zip')
  end

  def verify_diagnostics(stderr)
    case @scenario
    when 'missing_commands', 'check_missing_commands'
      assert_includes stderr, '缺少命令 ss（软件包 iproute）'
      assert_includes stderr, '缺少命令 flock（软件包 util-linux）'
      assert_includes stderr, '缺少命令 sha256sum（软件包 coreutils）'
    when 'check_missing_mount'
      assert_includes stderr, '缺少命令 mount（软件包 util-linux）'
      assert_includes stderr, '缺少命令 umount（软件包 util-linux）'
    when 'online_check_missing_unzip'
      assert_includes stderr, '缺少命令 unzip（软件包 unzip）'
    end
    assert_includes stderr, 'TCP 5236 已被占用' if @scenario == 'check_busy'
    assert_includes stderr, '已有安装记录' if @scenario == 'check_record'
    assert_includes stderr, '服务已存在：DmAPService.service' if @scenario == 'check_service'
    assert_includes stderr, 'CHARSET 仅支持 0（GB18030）或 1（UTF-8）' if @scenario == 'invalid_charset'
    assert_includes stderr, '未能确认操作系统认证会话' if @scenario == 'osauth_denied'
    assert_equal 2, stderr.scan('已按 --force 继续').size if @scenario == 'force_resources'
    assert_equal @installed ? 1 : 0, stderr.scan('【安装完成】本实例仅供开发和联调，禁止用于生产环境。').size
    assert stderr.rstrip.end_with?('验证备份恢复及故障切换方案。') if @installed
  end

  def verify_log(terminal)
    logs = Dir.glob('dm8-install-log-*.log')
    assert_equal @checking || @scenario == 'truncated_pipe' ? 0 : 1, logs.size
    return if logs.empty?

    log = logs.first
    assert_equal 0600, File.stat(log).mode & 0777
    output = File.read(log)
    assert_includes output, '本脚本仅适用于开发环境'
    assert_equal @installed, output.include?('SYSDBA=')
    return unless @installed

    assert_includes output, 'vendor-install-detail'
    refute_includes terminal, 'vendor-install-detail'
    File.readlines('passwords', chomp: true).each do |line|
      assert_includes output.lines.map(&:chomp), line
      refute_includes terminal, line.split('=', 2).last
    end
    vendor_tmp = File.read('vendor-tmp-used').chomp
    assert_match(%r{/dm8-media\.[^/]+/installer\z}, vendor_tmp)
    assert_equal File.read('vendor-tmp-owner').chomp, vendor_tmp
    refute File.exist?(vendor_tmp)
  end

  def verify_login(script, home)
    cmd = 'source "$1"; printf "%s\n" "$DM_HOME" "$(command -v disql)" "${LD_LIBRARY_PATH%%:*}"'
    env = {'HOME' => File.join(@root, 'dmdba'), 'PATH' => SimulatedHost::BIN}
    paths, status = Open3.capture2(env, 'bash', '-c', cmd, 'bash', script, unsetenv_others: true)
    assert status.success?
    assert_equal [home, File.join(home, 'bin/disql'), File.join(home, 'bin')], paths.lines.map(&:chomp)
  end

  def verify_configuration
    assert_equal 0600, File.stat('passwords').mode & 0777
    assert_equal 'N', REXML::Document.new(File.read('observed.xml')).root.elements['INIT_DB'].text
    params = File.readlines('observed.ctl', chomp: true).grep(/=/).map { |line| line.split('=', 2) }.to_h
    assert_equal(@external_data || File.join(@home, 'data'), params.fetch('SYSTEM_PATH'))
    assert_equal(@scenario == 'charset_gb18030' ? '0' : '1', params.fetch('CHARSET'))
    assert_equal(@scenario == 'auto_adj_enabled' ? '1' : '0', params.fetch('AUTO_ADJ_PARA'))
    %w[PAGE_SIZE EXTENT_SIZE].each { |key| assert_equal '32', params.fetch(key) }
    refute_equal params.fetch('SYSDBA_PWD'), params.fetch('SYSAUDITOR_PWD')
  end

  def verify_cleanup(status, stderr)
    %w[passwords user group auth-member auth-group dmdba svc.conf DmAPService.service DmServiceDMSERVER.service].each do |name|
      refute File.exist?(name), name
    end
    refute File.exist?('record') unless @scenario == 'check_record'
    case @scenario
    when 'media_failure'
      assert File.exist?('observed.xml')
      assert_equal 21, status.exitstatus, stderr
      assert_includes stderr, '本次安装已回退。'
    when 'iso_failure', 'sql_failure', 'osauth_denied'
      assert File.exist?('observed.xml')
      assert_includes stderr, '本次安装已回退。'
    when 'online_bad_hash', 'online_package_failure', 'online_two_payloads'
      assert File.exist?('lock')
    else
      refute File.exist?('lock')
    end
  end

  def verify_result(status, stdout, stderr)
    assert_equal @installed || CHECKS.include?(@scenario), status.success?, stderr
    verify_diagnostics(stderr)
    verify_log(stdout + stderr)
    if @installed
      assert_includes stderr, '正在注册并启动'
      assert_includes stderr, 'disql /@localhost:5236 as sysdba'
      verify_login('dmdba/.bash_profile', @home)
    end
    if @installed || @scenario == 'stuck'
      verify_configuration
    else
      verify_cleanup(status, stderr)
    end
    if PACKAGES.key?(@scenario)
      assert_equal PACKAGES.fetch(@scenario) + "\n", File.read('package-manager')
    else
      refute File.exist?('package-manager')
    end
    assert_empty Dir.glob('{dm8-install.*,dm8-media.*,mounted}')
  end

  def exercise(shell, scenario = 'success')
    @scenario = scenario
    @installed = INSTALLS.include?(scenario)
    @checking = CHECKS.include?(scenario) || REJECTED_CHECKS.include?(scenario)
    @online = scenario.start_with?('online')
    env = environment
    media = prepare_media(env)
    host = SimulatedHost::HOST.dup
    case @scenario
    when 'missing_commands', 'check_missing_commands'
      host << "\nunset -f ss flock curl\n"
    when 'check_missing_mount'
      host << "\nunset -f mount umount\n"
    end
    entry = host + "\n" + SimulatedHost::INSTALLER
    File.write('test-entry', entry)
    args = []
    args << '--force' if @scenario.start_with?('force_')
    args << '--check' if @checking
    args << File.join(@root, media) if media
    piped = %w[online online_check truncated_pipe].include?(@scenario)
    entry = SimulatedHost.truncate(entry) if @scenario == 'truncated_pipe'
    command = [shell, *(piped ? %w[-s --] : ['test-entry']), *args]
    stdout, stderr, status = Timeout.timeout(15) do
      Open3.capture3(env, *command, stdin_data: piped ? entry : '', unsetenv_others: true)
    end
    verify_result(status, stdout, stderr)
    env
  end

  %w[bash zsh].each do |shell|
    define_method("test_coexisting_installs_#{shell}") do
      in_host do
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
          out, status = Open3.capture2e(second.merge(key => existing), shell, 'test-entry', '--check', command.last, unsetenv_others: true)
          refute status.success?
          assert_includes out, '路径已存在'
        end
        out, status = Open3.capture2e(second.merge('PORT_NUM' => '5236'), *command, unsetenv_others: true)
        refute status.success?
        assert_includes out, '已分配'
        out, status = Open3.capture2e(second, *command, unsetenv_others: true)
        assert status.success?, out
        assert File.exist?(File.join(second_home, 'data/DAMENG/dm.ini'))
        assert_equal original_profile, File.binread('dmdba/.bash_profile')
        verify_login(File.join(second_home, 'dm8-env.sh'), second_home)
        assert File.exist?('passwords-SECOND')
        out, status = SimulatedHost.uninstall(first, '--yes')
        refute status.success?
        assert_includes out, 'SECOND'
        out, status = SimulatedHost.uninstall(second, '--yes')
        assert status.success?, out
        refute File.exist?(second_home)
        refute File.exist?('passwords-SECOND')
        assert File.exist?('DmServiceDMSERVER.service')
        assert File.exist?('DmAPService.service')
        assert File.exist?(File.join(@home, 'data/DAMENG/dm.ini'))
        out, status = SimulatedHost.uninstall(first, '--yes')
        assert status.success?, out
      end
    end
  end

  %w[new existing].product(%w[bash zsh]).each do |account, shell|
    define_method("test_roundtrip_#{account}_#{shell}") do
      in_host do
        if account == 'existing'
          FileUtils.mkdir_p('dmdba')
          File.write('dmdba/.bash_profile', "# original\n")
          FileUtils.touch(%w[user group auth-group dmdba/keep])
          @external_data = File.join(File.realpath('.'), 'new parent/data')
        end
        env = exercise(shell)
        out, status = SimulatedHost.uninstall(env, '--check')
        assert status.success?, out
        assert File.exist?('passwords')
        out, status = SimulatedHost.uninstall(env, '--yes')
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
        else
          %w[group user dmdba].each { |path| refute File.exist?(path) }
        end
      end
    end
  end

  %w[bash zsh].product(INSTALLS + CHECKS + REJECTED_CHECKS + FAILURES).each do |shell, scenario|
    define_method("test_#{shell}_#{scenario}") do
      in_host { exercise(shell, scenario) }
    end
  end
end
