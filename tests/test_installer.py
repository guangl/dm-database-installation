"""Run the installer with sandbox paths, simulated system administration and DM media."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET

SCRIPT = Path(__file__).resolve().parents[1] / "install-dameng-dm8-standalone-linux.sh"

# Only calls below handle accounts, systemd, and ownership in this simulation.
HOST = r'''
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
            memory = 1048575 if scenario == 'low_memory' else 1048576
            (root / 'meminfo').write_text(f'MemAvailable: {memory} kB\n')
            media = root / 'DMInstall.bin'
            media.write_text(MEDIA)
            media.chmod(0o755)
            src = SCRIPT.read_text()
            for path, name in {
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
            for tool in ('od', 'stat', 'rm', 'realpath'):
                env['GNU_' + tool.upper()] = shutil.which('g' + tool) or shutil.which(tool)
            if scenario.startswith('split'):
                for name in ('tmpfs', 'datafs'):
                    (root / name).mkdir()
                env.update(DM_INSTALL_TMPDIR=str(root / 'tmpfs'), DM_DATA_DIR=str(root / 'datafs/new'),
                           TEST_DATA_FREE=str(10240 * 1024 - int(scenario == 'split_low')))
            if scenario == 'wrong_os':
                env['DM_MEDIA_NAME'] = 'dm8_20240116_x86_rh8_64.iso'
            if scenario == 'wrong_cpu':
                env['TEST_CPU'] = 'aarch64'
            if scenario == 'low_cpu':
                env['TEST_CORES'] = '1'
            if scenario == 'low_disk':
                env['TEST_FREE'] = str(17 * 1024**2 - 1)
            args = [shell, str(entry)]
            if scenario in ('check', 'split_ok', 'split_low'):
                args.append('--check')
            p = subprocess.run([*args, str(media)], env=env, capture_output=True, timeout=10)
            self.assertEqual(p.returncode == 0, scenario in ('success', 'check', 'split_ok'), p.stderr)
            if scenario in ('success', 'stuck'):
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
                if scenario in ('media_failure', 'sql_failure'):
                    self.assertTrue((root / 'observed.xml').exists(), p.stderr)
                else:
                    self.assertFalse((root / 'lock').exists(), p.stderr)
            self.assertFalse(list(root.glob('dm8-install.*')))

    def test_install_and_preflight(self):
        for shell in ('bash', 'zsh'):
            for scenario in ('check', 'wrong_os', 'wrong_cpu', 'low_cpu', 'low_memory',
                             'low_disk', 'split_ok', 'split_low', 'media_failure', 'sql_failure', 'stuck', 'success'):
                with self.subTest(shell=shell, scenario=scenario):
                    self.exercise(shell, scenario)


if __name__ == '__main__':
    unittest.main()
