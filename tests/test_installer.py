"""Run the installer with sandbox paths, simulated system administration and DM media."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
import zipfile
import xml.etree.ElementTree as ET

SCRIPT = Path(__file__).resolve().parents[1] / "install-dameng-dm8-standalone-linux.sh"

# Only calls below handle accounts, systemd, and ownership in this simulation.
HOST = r'''
curl() {
  local last
  for last in "$@"; do :; done
  case $last in
    https://raw.githubusercontent.com/guangl/dm-database-installation/media-catalog/catalog.json)
      [[ $SCENARIO != online_api_check ]] || return 28
      cat "$ROOT/catalog";;
    https://api.github.com/repos/guangl/dm-database-installation/contents/catalog.json*) cat "$ROOT/catalog";;
    https://download.dameng.com/*)
      case " $* " in
        *" --head "*) printf 'content-length: %s\r\n' "$(wc -c < "$ROOT/archive" | tr -d ' ')";;
        *) while [[ $1 != -o ]]; do shift; done
           cp "$ROOT/archive" "$2";;
      esac ;;
    *) return 1;;
  esac
}
mount() {
  local dest
  for dest in "$@"; do :; done
  cp "$ROOT/DMInstall.bin" "$dest/DMInstall.bin"
  touch "$ROOT/mounted"
}
mountpoint() { test -f "$ROOT/mounted"; }
umount() { rm "$ROOT/mounted"; }
uname() {
  case "$1" in -s) echo Linux;; -r) echo simulated;; -m) echo "$TEST_CPU";; esac
}
nproc() { echo "$TEST_CORES"; }
findmnt() { echo /dev/simulated; }
ss() { :; }
flock() { :; }
chown() { :; }
getconf() { echo 64; }
getent() {
  case "$1" in
    passwd) [[ -f "$ROOT/user" ]] || return 2
      printf 'dmdba:x:1200:1200::%s/dmdba:/bin/bash\n' "$ROOT" ;;
    group) test -f "$ROOT/group" ;;
  esac
}
id() {
  [[ -f "$ROOT/user" ]] || return 1
  case "$1" in -gn) echo dinstall;; -u) echo 1200;; esac
}
useradd() {
  if [[ $1 == -D ]]; then echo "HOME=$ROOT"; else touch "$ROOT/user"; mkdir "$ROOT/dmdba"; fi
}
groupadd() { touch "$ROOT/group"; }
groupdel() { rm "$ROOT/group"; }
userdel() { rm "$ROOT/user"; if [[ $1 == -r ]]; then rm -r "$ROOT/dmdba"; fi; }
df() {
  if [[ $SCENARIO == split* ]]; then
    case "$4" in
      */tmpfs) echo 2097152;;
      */datafs) echo "$TEST_DATA_FREE";;
      *) echo 5242880;;
    esac
    return
  fi
  printf 'Avail\n%s\n' "$TEST_FREE"; }
systemctl() {
  if [[ $1 == show ]]; then
    if [[ -f "$ROOT/$4" ]]; then echo LoadState=loaded; else echo LoadState=not-found; return 4; fi
  elif [[ $1 == stop && $SCENARIO == stuck ]]; then return 1
  fi
}
runuser() { shift 3; "$@"; }
od() { "$GNU_OD" "$@"; }
stat() {
  if [[ $SCENARIO == split* && $2 == %d ]]; then
    case "$4" in */tmpfs) echo 2;; */datafs) echo 3;; *) echo 1;; esac
  else "$GNU_STAT" "$@"; fi
}
rm() { "$GNU_RM" "$@"; }
realpath() { "$GNU_REALPATH" "$@"; }
mktemp() { "$GNU_MKTEMP" "$@"; }
bash() {
  if [[ $1 == -c ]]; then return 0; fi
  case "${1##*/}" in
    root_installer.sh) touch "$ROOT/DmAPService.service" "$ROOT/svc.conf";;
    dm_service_installer.sh) touch "$ROOT/DmService${5}.service";;
    dm_service_uninstaller.sh) rm "$ROOT/$3.service";;
    *) return 1;;
  esac
}
'''
MEDIA = '''#!/bin/sh
set -eu
echo vendor-install-detail
cp "$2" "$ROOT/observed.xml"
[ "$SCENARIO" != media_failure ] || exit 21
mkdir -p "$DM_PATH/data/DAMENG" "$DM_PATH/bin"
echo ini > "$DM_PATH/data/DAMENG/dm.ini"
cat > "$DM_PATH/bin/disql" <<'SQL'
#!/bin/sh
cat >/dev/null
[ "$SCENARIO" = success ]
SQL
chmod +x "$DM_PATH/bin/disql"
'''


class Installer(unittest.TestCase):
    def exercise(self, shell, scenario):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            home = root / 'dmdba/dmdbms'
            (root / 'os-release').write_text('ID=centos\nVERSION_ID=7\n')
            memory = 1048575 if scenario in ('low_memory', 'force_resources') else 1048576
            (root / 'meminfo').write_text(f'MemAvailable: {memory} kB\n')
            media = root / 'DMInstall.bin'
            media.write_text(MEDIA)
            media.chmod(0o755)
            src = SCRIPT.read_text()
            for path, name in {
                '/var/log/dm8-install-': 'dm8-install-log-',
                '/etc/os-release': 'os-release', '/run/systemd/system': '.',
                '/proc/meminfo': 'meminfo', '/root/dm8-initial-passwords': 'passwords',
                '/run/lock/install-dm8.lock': 'lock', '/etc/dm_svc.conf': 'svc.conf',
                '/run/dm8-install.': 'dm8-install.', '/var/mail/dmdba': 'mailbox',
                '/var/spool/mail/dmdba': 'spool', '/etc/kylin-release': 'kylin-release',
            }.items():
                src = src.replace(path, str(root / name))
            src = src.replace('(( EUID == 0 ))', 'true')
            entry = root / 'test-entry'
            entry.write_text(HOST + '\n' + src)
            env = dict(PATH=os.environ['PATH'], LC_ALL='C', ROOT=str(root),
                       DM_PATH=str(home), DM_INSTALL_TMPDIR=str(root), SCENARIO=scenario,
                       DM_MEDIA_NAME='dm8_20240116_x86_rh7_64.iso',
                       TEST_CPU='x86_64', TEST_CORES='2', TEST_FREE=str(17 * 1024**2))
            for tool in ('od', 'stat', 'rm', 'realpath', 'mktemp'):
                env['GNU_' + tool.upper()] = shutil.which('g' + tool) or shutil.which(tool)
            if scenario.startswith('split'):
                for name in ('tmpfs', 'datafs'):
                    (root / name).mkdir()
                env.update(DM_INSTALL_TMPDIR=str(root / 'tmpfs'), DM_DATA_DIR=str(root / 'datafs/new'),
                           TEST_DATA_FREE=str(10240 * 1024 - int(scenario == 'split_low')))
            if scenario in ('wrong_os', 'force_wrong_os'):
                env['DM_MEDIA_NAME'] = 'dm8_20240116_x86_rh8_64.iso'
            if scenario == 'wrong_cpu':
                env['TEST_CPU'] = 'aarch64'
            if scenario in ('low_cpu', 'force_resources'):
                env['TEST_CORES'] = '1'
            if scenario in ('low_disk', 'force_resources'):
                env['TEST_FREE'] = str(17 * 1024**2 - 1)
            success = scenario in ('force_resources', 'success', 'iso', 'online', 'online_bin', 'online_direct_iso', 'online_direct_bin', 'online_debian', 'online_arch', 'online_arch_rh7', 'online_debian_centos')
            checking = scenario in ('check', 'split_ok', 'split_low', 'online_check', 'online_api_check')
            online = scenario.startswith('online')
            if online or scenario.startswith('iso'):
                image_name = 'dm8_20261109_x86_CentOS7_64.iso'
                if scenario.startswith('online_arch'):
                    (root / 'os-release').write_text('ID=arch\n')
                if scenario.startswith('online_debian'):
                    (root / 'os-release').write_text('ID=debian\nVERSION_ID=13\n')
                if scenario in ('online_debian', 'online_arch_rh7'):
                    image_name = 'dm8_20261109_x86_rh7_64.iso'
                disk = root / image_name
                disk.write_bytes(bytes(32769) + b'CD001')
                env['TEST_FREE'] = str(20 * 1024**2)
                if online:
                    url = '/eco/adapter/DM8/202611/' + image_name.replace('.iso', '.zip')
                    with zipfile.ZipFile(root / 'archive', 'w') as package:
                        payload = media if scenario == 'online_bin' else disk
                        package.write(payload, payload.name)
                        digest = hashlib.sha256(payload.read_bytes()).hexdigest()
                        if scenario == 'online_bad_hash':
                            digest = '0' * 64
                        package.writestr(payload.name + '_sha256.txt', digest)
                    if scenario in ('online_direct_iso', 'online_direct_bin'):
                        direct = disk if scenario == 'online_direct_iso' else media
                        url = '/eco/adapter/DM8/202611/' + direct.name
                        shutil.copyfile(direct, root / 'archive')
                    if scenario == 'online_unmatched':
                        (root / 'os-release').write_text('ID=centos\nVERSION_ID=8\n')
                    row = dict(version='DM8', cpu='X86',
                               os='rhel7' if '_rh7_' in image_name else 'CentOS7',
                               url='https://download.dameng.com' + url)
                    if scenario in ('online_arch', 'online_debian'):
                        target = 'rhel' if '_rh7_' in image_name else 'centos'
                        row.update(os='展示名', platform='展示分组',
                                   os_release=dict(id=target, version_id='7', service_pack=''))
                    (root / 'catalog').write_text(json.dumps([row]))
                else:
                    media = disk
            args = [shell, str(entry)]
            if scenario.startswith('force_'):
                args.append('--force')
            if checking:
                args.append('--check')
            if not online:
                args.append(str(media))
            if success:
                env['SCENARIO'] = 'success'
            input_bytes = None
            if scenario in ('online', 'online_check', 'truncated_pipe'):
                args = [shell, '-s', '--', *args[2:]]
                input_bytes = entry.read_bytes()
                if scenario == 'truncated_pipe':
                    input_bytes = input_bytes[:input_bytes.rindex(b'} </dev/null')]
            p = subprocess.run(args, input=input_bytes, env=env, capture_output=True, timeout=10)
            self.assertEqual(p.returncode == 0, (success or scenario in ('check', 'split_ok', 'online_check', 'online_api_check')), p.stderr)
            if scenario == 'force_resources':
                self.assertEqual(p.stderr.count('已按 --force 继续'.encode()), 2)
            notice = '【安装完成】本实例仅供开发和联调，禁止用于生产环境。'.encode()
            self.assertEqual(p.stderr.count(notice), int(success))
            if success:
                self.assertTrue(p.stderr.rstrip().endswith('验证备份恢复及故障切换方案。'.encode()))
            logs = list(root.glob('dm8-install-log-*.log'))
            expected_log = not checking and scenario != 'truncated_pipe'
            self.assertEqual(len(logs), int(expected_log))
            if logs:
                self.assertEqual(logs[0].stat().st_mode & 0o777, 0o600)
                output = logs[0].read_bytes()
                self.assertIn('本脚本仅适用于开发环境'.encode(), output)
                self.assertEqual(b'SYSDBA=' in output, success)
                if success:
                    self.assertIn(b'vendor-install-detail', output)
                    self.assertNotIn(b'vendor-install-detail', p.stdout + p.stderr)
                    self.assertIn('正在注册并启动'.encode(), p.stderr)
                    for line in (root / 'passwords').read_bytes().splitlines():
                        self.assertIn(line, output.splitlines())
                        self.assertNotIn(line.split(b'=', 1)[1], p.stdout + p.stderr)
            if success or scenario == 'stuck':
                self.assertTrue((root / 'passwords').exists(), p.stderr)
                self.assertEqual((root / 'passwords').stat().st_mode & 0o777, 0o600)
                params = ET.parse(root / 'observed.xml').find('DB_PARAMS')
                self.assertEqual(params.findtext('PATH'), str(home / 'data'))
                self.assertEqual(params.findtext('PAGE_SIZE'), '32')
                self.assertEqual(params.findtext('EXTENT_SIZE'), '32')
                self.assertNotEqual(params.findtext('SYSDBA_PWD'), params.findtext('SYSAUDITOR_PWD'))
            else:
                for name in ('passwords', 'user', 'group', 'dmdba', 'svc.conf',
                             'DmAPService.service', 'DmServiceDMSERVER.service'):
                    self.assertFalse((root / name).exists(), (name, p.stderr))
                if scenario in ('media_failure', 'sql_failure', 'iso_failure'):
                    self.assertTrue((root / 'observed.xml').exists(), p.stderr)
                elif scenario != 'online_bad_hash':
                    self.assertFalse((root / 'lock').exists(), p.stderr)
            self.assertFalse(list(root.glob('dm8-install.*')))
            self.assertFalse(list(root.glob('dm8-media.*')))
            self.assertFalse((root / 'mounted').exists())

    def test_install_and_preflight(self):
        for shell in ('bash', 'zsh'):
            for scenario in ('force_resources', 'force_wrong_os', 'check', 'wrong_os', 'wrong_cpu', 'low_cpu', 'low_memory',
                             'low_disk', 'split_ok', 'split_low', 'media_failure', 'sql_failure', 'stuck', 'success', 'iso',
                             'iso_failure', 'online', 'online_check', 'online_bin', 'online_bad_hash',
                             'online_unmatched', 'online_api_check', 'online_direct_bin', 'online_direct_iso', 'online_debian', 'online_arch', 'online_arch_rh7', 'online_debian_centos', 'truncated_pipe'):
                with self.subTest(shell=shell, scenario=scenario):
                    self.exercise(shell, scenario)


if __name__ == '__main__':
    unittest.main()
