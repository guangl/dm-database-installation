set -euo pipefail
script_name=$0
registry=/var/lib/dm8-standalone-install
instance_name_pattern='^[A-Za-z][A-Za-z0-9_]{0,31}$'

# 安装和卸载持有同一把锁，直到脚本退出（包括安装失败时的回退）。
acquire_lock() {
  exec 9</run/lock
  flock -n 9 || die "$1"
}

unit_state() {
  local value

  value=$(systemctl show -p LoadState "$1") || [[ $value == LoadState=not-found ]] || return 1
  [[ $value == LoadState=?* ]] || return 1
  printf '%s' "${value#LoadState=}"
}

object_identity() {
  stat -c '%d:%i' -- "$1"
}

verify_record_checksum() (
  cd -- "$1" && sha256sum --check --status complete
)

# 和 complete_record 的写入顺序一致。核对其他实例时由调用方声明同名局部变量。
read_layout() {
  {
    IFS= read -r -d '' instance && IFS= read -r -d '' db &&
    IFS= read -r -d '' home && IFS= read -r -d '' data && IFS= read -r -d '' account_home
  } < "$1/layout"
}

# 恢复共享账户原有的登录配置。调用方负责管理恢复标记和失败重试。
restore_login_profile() {
  local saved=$1 user_home=$2
  runuser -u dmdba -- rm -f -- "$user_home/.bash_profile" || return "$?"
  if [[ -f $saved/profile.tar ]]; then
    runuser -u dmdba -- tar -C "$user_home" -xpf - < "$saved/profile.tar"
  fi
}
