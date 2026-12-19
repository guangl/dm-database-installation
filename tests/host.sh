install_test_packages() {
  printf '%s\n' "$*" >> "$ROOT/package-manager"
  [[ $SCENARIO != online_package_failure ]] || return 1
  case "$*" in
    'apt install -y unzip'|'yum install -y unzip'|'pacman -S --needed --noconfirm unzip')
      ln -s "$SYSTEM_UNZIP" "$ROOT/bin/unzip" ;;
    'yum install -y iproute util-linux coreutils')
      ss() { :; }
      flock() { :; }
      ln -s "$SYSTEM_SHA256SUM" "$ROOT/bin/sha256sum" ;;
    *) return 2 ;;
  esac
}
apt() { install_test_packages apt "$@"; }
yum() { install_test_packages yum "$@"; }
pacman() { install_test_packages pacman "$@"; }

curl() {
  local last
  for last in "$@"; do :; done
  case $last in
    https://raw.githubusercontent.com/guangl/dm-database-installation/main/catalog.tsv)
      [[ $SCENARIO != online_api_check ]] || return 28
      cat "$ROOT/catalog";;
    https://api.github.com/repos/guangl/dm-database-installation/'contents/catalog.tsv?ref=main') cat "$ROOT/catalog";;
    https://download.dameng.com/*)
      case " $* " in
        *" --head "*)
          case $SCENARIO in
            online_check_oversize) echo 'Content-Length: 18446744073709551616'; return ;;
            online_check_conflict) echo 'Content-Length: 42' ;;
            online_check) printf 'HTTP/1.1 200 Connection established\r\nContent-Length: 0\r\n\r\nHTTP/2 200\r\n' ;;
          esac
          printf 'content-length: %s\r\n' "$(wc -c < "$ROOT/archive" | tr -d ' ')";;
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
lscpu() { echo "$TEST_CPU"; }
findmnt() { echo /dev/simulated; }
ss() { if [[ $SCENARIO == check_busy ]]; then echo LISTEN; fi; }
flock() { :; }
chown() {
  if [[ $2 == */dm8-media.*/installer ]]; then
    [[ $1 == dmdba:dinstall ]] || return 1
    printf '%s\n' "$2" > "$ROOT/vendor-tmp-owner"
  fi
}
getconf() { echo 64; }
getent() {
  case "$1" in
    passwd) [[ -f "$ROOT/user" ]] || return 2
      printf 'dmdba:x:1200:1200::%s/dmdba:/bin/bash\n' "$ROOT" ;;
    group)
      if [[ $2 == dmdba ]]; then
        [[ -f $ROOT/auth-group ]] || return 2
        if [[ -f $ROOT/auth-member ]]; then echo dmdba:x:1201:dmdba; else echo dmdba:x:1201:; fi
      else
        [[ -f $ROOT/group ]] || return 2
        echo dinstall:x:1200:
      fi ;;
  esac
}
id() {
  [[ -f "$ROOT/user" ]] || return 1
  case "$1" in -Gn) if [[ -f $ROOT/auth-member ]]; then echo 'dinstall dmdba'; else echo dinstall; fi;; -gn) echo dinstall;; -u) echo 1200;; esac
}
useradd() {
  if [[ $1 == -D ]]; then echo "HOME=$ROOT"; else touch "$ROOT/user"; mkdir "$ROOT/dmdba"; fi
}
groupadd() { if [[ $1 == dmdba ]]; then touch "$ROOT/auth-group"; else touch "$ROOT/group"; fi; }
groupdel() { if [[ $1 == dmdba ]]; then rm "$ROOT/auth-group"; else rm "$ROOT/group"; fi; }
usermod() { [[ "$*" == '-a -G dmdba dmdba' ]] && touch "$ROOT/auth-member"; }
gpasswd() { [[ "$*" == '-d dmdba dmdba' ]] && rm "$ROOT/auth-member"; }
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
    if [[ $3 == ExecStart ]]; then
      if [[ $SCENARIO == rollback_unit ]]; then echo 'ExecStart={ path=/other/program ; ... }'; return; fi
      echo "ExecStart={ path=$DM_PATH/bin/${4%.service} ; ... }"
      return
    fi
    if [[ -f "$ROOT/$4" || ( $SCENARIO == check_service && $4 == DmAPService.service ) ]]; then echo LoadState=loaded; else echo LoadState=not-found; return 4; fi
  elif [[ $1 == restart ]]; then
    [[ -e $ROOT/osauth-configured ]] && touch "$ROOT/osauth-restarted"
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
rmdir() { "$GNU_RMDIR" "$@"; }
realpath() { "$GNU_REALPATH" "$@"; }
mktemp() { "$GNU_MKTEMP" "$@"; }
bash() {
  if [[ $1 == -c ]]; then
    if [[ $2 == *'/dev/tcp/'* ]]; then return 0; fi
    command bash "$@"
    return
  fi
  case "${1##*/}" in
    root_installer.sh) touch "$ROOT/DmAPService.service" "$ROOT/svc.conf";;
    dm_service_installer.sh) touch "$ROOT/registered"; touch "$ROOT/DmService${5}.service";;
    dm_service_uninstaller.sh)
      rm "$ROOT/$3.service"
      if [[ $SCENARIO == rollback_replaced && $3 == DmAPService ]]; then
        mv "$DM_PATH" "$DM_PATH.original"
        mkdir "$DM_PATH"
        echo keep > "$DM_PATH/other"
      fi ;;
    *) return 1;;
  esac
}
