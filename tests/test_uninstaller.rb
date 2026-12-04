require 'minitest/autorun'
require 'tmpdir'
require 'open3'
require 'fileutils'

class UninstallerTest < Minitest::Test
  SCRIPT = File.read(File.expand_path('../uninstall-dameng-dm8-standalone-linux.sh', __dir__))
  HOST = <<~'SH'
    uname() { echo Linux; }
    realpath() { (cd -- "$3" && pwd -P); }
    getent() { echo 'dmdba:x:123:123::/home/dmdba:/bin/bash'; }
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
        stop) echo "$2" >> "$root/stops"; [[ $scenario != stuck ]];;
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
    File.write(File.join(@home, 'uninstall.sh'), "#!/bin/sh\nread answer\n[ \"$answer:$1\" = y:-i ] && rm bin/dmserver\n")
    File.chmod(0755, File.join(@home, 'uninstall.sh'))
    @script = SCRIPT.sub('set -eu', HOST + "\nset -eu").sub('EUID == 0', '1')
                    .sub('/run/lock/install-dm8.lock', '"$root/lock"').sub('/usr/lib/systemd/system/$name', '$root/$name')
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def invoke(scenario, *args)
    env = {'root' => @root, 'DM_INSTALL_DIR' => @home, 'DM_DATA_DIR' => File.dirname(@data),
           'INSTANCE_NAME' => 'APP', 'DB_NAME' => 'MYDB', 'scenario' => scenario}
    Open3.capture2e(env, 'bash', '-s', '--', *args, stdin_data: @script)
  end

  def test_preview_and_remove
    output, status = invoke('ok')
    assert status.success?, output
    refute File.exist?(File.join(@root, 'stops'))
    output, status = invoke('ok', '--yes')
    assert status.success?, output
    assert_equal %w[DmServiceAPP.service DmAPService.service], File.readlines(File.join(@root, 'stops'), chomp: true)
    assert_equal 'database', File.read(File.join(@data, 'SYSTEM.DBF'))
  end

  def test_default_nested_data_and_partially_removed_service
    nested = File.join(@home, 'data/MYDB')
    FileUtils.mkdir_p(File.dirname(nested))
    FileUtils.mv(@data, nested)
    @data = nested
    File.unlink(File.join(@root, 'DmServiceAPP.service'))
    output, status = invoke('ok', '--yes')
    assert status.success?, output
    assert_equal 'database', File.read(File.join(nested, 'SYSTEM.DBF'))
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
