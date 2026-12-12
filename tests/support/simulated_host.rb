# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'digest'
require 'open3'

# Run the standalone scripts against a private filesystem and a minimal PATH.
# The same shell stubs implement installation, preview, rollback and removal.
module SimulatedHost
  module_function

  def tool(*names)
    names.each do |name|
      ENV.fetch('PATH').split(File::PATH_SEPARATOR).each do |dir|
        path = File.expand_path(name, dir)
        return path if File.file?(path) && File.executable?(path)
      end
    end
    raise "Missing #{names.join(' or ')}"
  end

  BIN = Dir.mktmpdir('dm8-tools-')
  Minitest.after_run { FileUtils.remove_entry(BIN) }
  %w[bash zsh awk cat chmod cp cut date dirname env grep head ln mkdir mv rmdir sed sleep touch tr wc tar].each do |name|
    File.symlink(tool(name), File.join(BIN, name))
  end
  GNU = %w[od stat rm realpath mktemp].each_with_object({}) do |name, paths|
    paths["GNU_#{name.upcase}"] = tool("g#{name}", name)
  end.freeze
  SHA256SUM = tool('gsha256sum', 'sha256sum')
  UNZIP = tool('unzip')

  def environment(root, home, scenario, missing: [])
    bin = File.join(root, 'bin')
    Dir.mkdir(bin)
    File.symlink(SHA256SUM, File.join(bin, 'sha256sum')) unless missing.include?('sha256sum')
    File.symlink(UNZIP, File.join(bin, 'unzip')) unless missing.include?('unzip')
    GNU.merge('PATH' => "#{bin}:#{BIN}", 'ROOT' => root, 'HOME' => root, 'TMPDIR' => root,
              'LC_ALL' => 'C', 'DM_PATH' => home, 'SCENARIO' => scenario,
              'SYSTEM_SHA256SUM' => SHA256SUM, 'SYSTEM_UNZIP' => UNZIP)
  end

  # Keep temporary paths in the child environment, never insert them as shell code.
  COMMON = {
    '(( EUID == 0 ))' => 'true',
    '/run/lock' => '"$ROOT"',
    '/var/lib/dm8-standalone-install' => '"$ROOT"/record'
  }.freeze
  INSTALL = {
    'PATH="$PATH:/usr/sbin:/sbin"' => 'PATH="$PATH"',
    '/var/log/dm8-install-' => '$ROOT/dm8-install-log-',
    '/etc/os-release' => '"$ROOT"/os-release',
    '/etc/kylin-release' => '"$ROOT"/kylin-release',
    '/run/systemd/system' => '"$ROOT"',
    '/proc/meminfo' => '"$ROOT"/meminfo',
    '/root/dm8-initial-passwords' => '"$ROOT"/passwords',
    '/tmp/hsperfdata_dmdba' => '"$ROOT"/javatmp',
    '/etc/dm_svc.conf' => '"$ROOT"/svc.conf',
    '/run/dm8-install.' => '"$ROOT"/dm8-install.',
    '/var/mail/dmdba' => '"$ROOT"/mailbox',
    '/var/spool/mail/dmdba' => '"$ROOT"/spool'
  }.freeze
  UNINSTALL = {
    '== 0:700' => "== #{Process.uid}:700",
    '/proc/self/mountinfo' => '"$ROOT"/mountinfo',
    '/usr/lib/systemd/system/$name' => '$ROOT/$name'
  }.freeze

  def script(action, replacements)
    source = File.read(File.expand_path("../../#{action}-dameng-dm8-standalone-linux.sh", __dir__))
    mappings = COMMON.merge(replacements)
    mappings.each_key do |needle|
      raise "Missing test substitution in #{action}: #{needle}" unless source.include?(needle)
    end
    source.gsub(Regexp.union(mappings.keys), mappings)
  end

  HOST = File.read(File.expand_path('../host.sh', __dir__))
  INSTALLER = script('install', INSTALL)
  UNINSTALLER = HOST + "\n" + script('uninstall', UNINSTALL)

  def truncate(script)
    closing = script.rindex('} </dev/null') || raise('Missing final command group')
    script[0...closing]
  end

  def uninstall(env, *args, script: UNINSTALLER, shell: 'bash')
    Open3.capture2e(env, shell, '-s', '--', *args, stdin_data: script, chdir: env.fetch('ROOT'), unsetenv_others: true)
  end
end
