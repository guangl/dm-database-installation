#!/usr/bin/env bash
# 由 ruby scripts/build.rb 生成，请修改 src/ 中的源文件。
# src/uninstall/options.sh
# 单机开发环境。整段输入解析完成后才执行，避免截断的下载开始停服。

set -euo pipefail
script_name=$0

die() {
  printf '%s\n' "$*" >&2
  exit 1
}

usage() {
  printf '%s\n' "用法：sudo bash $script_name [--check | --yes]" \
    '  --check  预览卸载范围（默认）' \
    '  --yes    停止实例，永久删除本次安装的软件和数据库'
}

parse_args() {
  case ${1:---check} in
    --help|-h)
      usage
      exit 0 ;;
    --check|--yes) mode=${1:---check} ;;
    *)
      usage >&2
      exit 1 ;;
  esac
  (( $# <= 1 )) || die '只接受一个选项。'
}

# src/shared/record.sh
require_record_directory() {
  [[ -d $1 && ! -L $1 && $(stat -c '%u:%a' -- "$1") == 0:700 ]] ||
    die "缺少可信的安装记录：$1。旧版安装请按 README 核对后手动卸载。"
}

# v2 重新枚举固定范围的文件，可同时发现归属标记被删除和凭空增加。
# 正在卸载等进度标记单独管理，不修改已校验的记录。
record_checksums() (
  local entry
  cd -- "$record" || return 1
  set -- version layout objects account gid
  for entry in profile.tar profile.absent profile.sha256 restore-profile remove-user remove-group auth-group; do
    [[ ! -L $entry ]] || return 1
    if [[ -e $entry ]]; then
      [[ -f $entry ]] || return 1
      set -- "$@" "$entry"
    fi
  done
  sha256sum "$@"
)

verify_record() {
  local expected actual
  require_record_directory "$record"
  [[ -f $record/complete && ! -L $record/complete ]] || die "安装记录不完整：$record"
  if [[ -e $record/version || -L $record/version ]]; then
    [[ -f $record/version && ! -L $record/version && $(cat "$record/version") == 2 ]] || die '安装记录版本无效'
    expected=$(cat "$record/complete")
    actual=$(record_checksums) || die '安装记录校验失败'
    [[ $expected == "$actual" ]] || die '安装记录校验失败'
  else
    (cd -- "$record" && sha256sum --check --status complete) || die '安装记录校验失败'
  fi
}

read_layout() {
  {
    IFS= read -r -d '' instance && IFS= read -r -d '' db &&
    IFS= read -r -d '' home && IFS= read -r -d '' data && IFS= read -r -d '' account_home
  } < "$record/layout" || die '安装布局不完整'
  local valid_name='^[A-Za-z][A-Za-z0-9_]{0,31}$'
  [[ $instance =~ $valid_name && $db =~ $valid_name && $home == /* && $data == /* &&
     $home != / && $data != / && $account_home == /* ]] || die '安装布局无效'
}

# 只接受一个有效配置项，忽略行尾注释，保留值内部的空格和等号供调用者校验。
ini_setting() {
  [[ -f $1 && ! -L $1 ]] || return 1
  LC_ALL=C awk -v key="$2" '
    toupper($0) ~ ("^[[:space:]]*" key "[[:space:]]*=") {
      count++
      sub(/^[^=]*=[[:space:]]*/, "")
      sub(/[;#].*/, "")
      sub(/[[:space:]]+$/, "")
      value=$0
    }
    END {if (count != 1 || value == "") exit 1; print value}
  ' "$1"
}

check_ini_name() {
  [[ $(ini_setting "$1" INSTANCE_NAME) == "$2" ]] ||
    die "实例配置与安装记录不符，INSTANCE_NAME 必须唯一且匹配：$1"
}

# src/uninstall/record.sh
read_record() {
  registry=/var/lib/dm8-standalone-install
  require_record_directory "$registry"
  record=$registry
  secondary=0
  if [[ -n ${INSTANCE_NAME:-} ]]; then
    [[ $INSTANCE_NAME =~ ^[A-Za-z][A-Za-z0-9_]{0,31}$ ]] || die '实例名无效'
    if [[ -d $registry/$INSTANCE_NAME.install ]]; then
      record=$registry/$INSTANCE_NAME.install
      secondary=1
    fi
  fi
  if (( ! secondary )); then
    local child
    if [[ -n ${ZSH_VERSION:-} ]]; then setopt localoptions nonomatch; fi
    for child in "$registry"/*.install; do
      [[ ! -e $child && ! -L $child ]] || die "请先卸载依赖共享服务的实例：${child##*/}"
    done
  fi
  verify_record
  has_profile_backup=0
  if [[ -f $record/profile.tar ]]; then has_profile_backup=1; fi
  read_layout
  [[ ${INSTANCE_NAME:-$instance} == "$instance" && ${DB_NAME:-$db} == "$db" &&
     $(realpath -m -- "${DM_INSTALL_DIR:-$home}") == "$home" &&
     $(realpath -m -- "${DM_DATA_DIR:-$data}") == "$data" ]] || die '参数与安装记录不符'
  unit=DmService$instance.service
}

check_instance() {
  # 兼容旧版重试记录。仅有停服标记时，数据目录仍在就必须核对配置。
  local ini=$data/$db/dm.ini
  if [[ ! -e $ini && ! -L $ini && -f $record/removing &&
        ( -f $record/removing-files || ( ! -e $data && ! -L $data ) ) ]]; then
    return 0
  fi
  check_ini_name "$ini" "$instance"
}

# src/uninstall/account.sh
# getent 返回 2 表示找不到指定条目，其他失败不能当作“已经删除”。
lookup_account() {
  getent "$1" "$2" || [[ $? == 2 ]]
}

check_group_members() {
  local name=$1 gid=$2 allowed=$3 others
  others=$(getent group "$name" | awk -F: '
    {n=split($4, members, ","); for (i=1; i<=n; i++) if (members[i] != "dmdba") print members[i]}')
  [[ -z $others ]] || die "$name 组已有其他用户"
  others=$(getent passwd | awk -F: -v gid="$gid" -v allowed="$allowed" '$4==gid && $1!=allowed {print $1}')
  [[ -z $others ]] || die "$name 组已有其他用户"
}

check_account() {
  local saved group_line auth_line saved_auth_gid removing_accounts=0
  if [[ -f $record/removing && ( -f $record/removing-files || ( ! -e $data && ! -L $data ) ) ]]; then
    removing_accounts=1
  fi
  saved=$(cat "$record/account")
  current_account=$(lookup_account passwd dmdba) || die '无法读取 dmdba 账户'
  if [[ -n $current_account ]]; then
    [[ $current_account == "$saved" ]] || die 'dmdba 账户已改变'
  else
    (( removing_accounts )) && [[ -f $record/remove-user ]] || die 'dmdba 账户缺失'
  fi

  group_line=$(lookup_account group dinstall) || die '无法读取 dinstall 组'
  install_gid=$(printf '%s\n' "$group_line" | cut -d: -f3)
  if [[ -n $install_gid ]]; then
    [[ $install_gid == "$(cat "$record/gid")" ]] || die 'dinstall 组已改变'
    if [[ -f $record/remove-group ]]; then check_group_members dinstall "$install_gid" dmdba; fi
  else
    (( removing_accounts )) && [[ -f $record/remove-group ]] || die 'dinstall 组缺失'
  fi

  remove_auth_group=0
  auth_gid=''
  [[ -f $record/auth-group ]] || return 0
  { IFS= read -r saved_auth_gid && IFS= read -r remove_auth_group; } < "$record/auth-group" || die '认证组记录不完整'
  [[ $saved_auth_gid =~ ^[0-9]+$ && $remove_auth_group == [01] ]] || die '认证组记录无效'
  auth_line=$(lookup_account group dmdba) || die '无法读取 dmdba 认证组'
  auth_gid=$(printf '%s\n' "$auth_line" | cut -d: -f3)
  if [[ -n $auth_gid ]]; then
    [[ $auth_gid == "$saved_auth_gid" ]] || die 'dmdba 认证组已改变'
    if (( remove_auth_group )); then check_group_members dmdba "$auth_gid" ''; fi
  else
    (( removing_accounts && remove_auth_group )) || die 'dmdba 认证组缺失'
  fi
}

remove_accounts() {
  local groups
  check_account
  if [[ -n $auth_gid && -n $current_account ]]; then
    groups=$(id -Gn dmdba)
    if [[ " $groups " == *" dmdba "* ]]; then gpasswd -d dmdba dmdba; fi
  fi
  if (( remove_auth_group )) && [[ -n $auth_gid ]]; then groupdel dmdba; fi
  if [[ -f $record/remove-user && -n $current_account ]]; then userdel dmdba; fi
  if [[ -f $record/remove-group && -n $install_gid ]]; then groupdel dinstall; fi
}

# src/shared/systemd.sh
unit_state() {
  local value

  value=$(systemctl show -p LoadState "$1") || [[ $value == LoadState=not-found ]] || return 1
  [[ $value == LoadState=?* ]] || return 1
  printf '%s' "${value#LoadState=}"
}

unit_belongs_to_install() {
  local name=$1 start
  start=$(systemctl show -p ExecStart "$name") || return 1
  [[ $start == *"{ path=$home/bin/${name%.service} ;"* ]]
}

# src/uninstall/services.sh
check_shared_services() {
  local installed loaded other service start

  installed=$(systemctl list-unit-files --no-legend --no-pager 'Dm*.service')
  loaded=$(systemctl list-units --all --plain --no-legend --no-pager 'Dm*.service')
  other=$(printf '%s\n' "$installed" "$loaded" | awk -v unit="$unit" -v secondary="$secondary" '
    $1 ~ /^Dm.*\.service$/ && $1 != unit && (secondary || $1 != "DmAPService.service") && !seen[$1]++ {print $1}')
  if (( ! secondary )); then
    [[ -z $other ]] || die "检测到其他达梦服务，请核对共享安装：$other"
    return
  fi
  while IFS= read -r service; do
    [[ -n $service ]] || continue
    start=$(systemctl show -p ExecStart "$service") || die "无法核对服务：$service"
    [[ $start != *"$home/"* && $start != *"$data/"* ]] || die "其他服务依赖此安装：$service"
  done <<< "$other"
}

# 单元文件既可能被原地编辑，也可能在相同路径被替换。
unit_file_snapshot() {
  local file=$1 identity digest
  [[ -f $file && ! -L $file ]] || return 1
  identity=$(stat -c '%d:%i' -- "$file") || return 1
  digest=$(sha256sum < "$file") || return 1
  printf '%s:%s %s' "$identity" "${digest%% *}" "$file"
}

inspect_unit() {
  local name=$1 state fragment
  state=$(unit_state "$name") || return 1
  [[ $state != not-found ]] || return 0
  [[ $state == loaded ]] || die "无法核对服务状态：$name"
  unit_belongs_to_install "$name" || die "服务启动路径与安装目录不符：$name"
  fragment=$(systemctl show -p FragmentPath "$name") || return 1
  fragment=${fragment#FragmentPath=}
  case $fragment in
    "/usr/lib/systemd/system/$name"|"/lib/systemd/system/$name"|"/etc/systemd/system/$name") ;;
    *) die "无法识别服务文件：$fragment" ;;
  esac
  unit_file_snapshot "$fragment"
}

preview_services() {
  server_unit=$(inspect_unit "$unit") || die "无法检查 $unit"
  ap_unit=''
  if (( ! secondary )); then ap_unit=$(inspect_unit DmAPService.service) || die '无法检查 DmAPService'; fi
  printf '【卸载目标】\n  实例名称：%s\n  数据库名：%s\n  软件目录：%s\n  数据目录：%s\n  实例配置：%s\n' \
    "$instance" "$db" "$home" "$data" "$data/$db/dm.ini"
  printf '\n【服务处理】\n'
  if [[ -n $server_unit ]]; then
    printf '  停止并注销：%s\n' "${server_unit#* }"
  else
    printf '  已注销：%s\n' "$unit"
  fi
  if (( secondary )); then
    echo '  保留共享服务：DmAPService.service'
  elif [[ -n $ap_unit ]]; then
    printf '  停止并注销：%s\n' "${ap_unit#* }"
  else
    echo '  已注销：DmAPService.service'
  fi
}

stop_services() {
  local snapshot
  for snapshot in "$server_unit" "$ap_unit"; do
    [[ -n $snapshot ]] || continue
    printf '  正在停止：%s\n' "${snapshot##*/}"
    systemctl stop "${snapshot##*/}"
  done
}

recheck_unit() {
  local name=$1 expected=$2 current active
  current=$(inspect_unit "$name") || die "无法复核服务：$name"
  [[ $current == "$expected" ]] || die "服务在停服期间发生变化：$name"
  [[ -n $current ]] || return 0
  active=$(systemctl show -p ActiveState "$name") || die "无法确认服务已停止：$name"
  [[ $active == ActiveState=inactive || $active == ActiveState=failed ]] || die "服务未停止：$name"
}

remove_services() {
  local snapshot file name current
  # 在注销任何一项之前，对已停服及预检时已缺失的服务一起复核。
  recheck_unit "$unit" "$server_unit"
  if (( ! secondary )); then recheck_unit DmAPService.service "$ap_unit"; fi
  for snapshot in "$server_unit" "$ap_unit"; do
    [[ -n $snapshot ]] || continue
    file=${snapshot#* }
    name=${file##*/}
    printf '  正在注销：%s\n' "$name"
    systemctl disable "$name"
    current=$(unit_file_snapshot "$file") || die "无法复核服务文件：$file"
    [[ $current == "$snapshot" ]] || die "服务文件已改变：$file"
    rm -f -- "$file"
    systemctl daemon-reload
    [[ $(unit_state "$name") == not-found ]] || die "服务注销失败：$name"
  done
}

# src/shared/objects.sh
object_identity() {
  [[ $1 == /* && $1 != / && ! -L $1 && $(realpath -e -- "$1") == "$1" ]] || return 1
  stat -c '%d:%i' -- "$1"
}

check_mounts() {
  local target=$1 id parent device root_name name rest
  while read -r id parent device root_name name rest; do
    printf -v name '%b' "$name" || return 1
    if [[ $name == "$target" || $name == "$target/"* ]]; then
      printf '目录含有挂载：%s\n' "$name" >&2
      return 1
    fi
  done < /proc/self/mountinfo
}

# 固定父目录后再核对并操作叶节点，避免祖先目录改名后解析到别处。
remove_from_parent() {
  local kind=$1 identity=$2 target=$3 leaf=${3##*/} parent
  # 回退时 errexit 已关闭，每个前置条件必须显式检查。
  [[ $target == /* && $target != / && -n $identity ]] || return 1
  cd -P -- "$(dirname -- "$target")" || return 1
  parent=$(pwd -P) || return 1
  [[ ${parent%/}/$leaf == "$target" && ! -L $leaf &&
     $(stat -c '%d:%i' -- "$leaf") == "$identity" ]] || {
    printf '对象已改变：%s\n' "$target" >&2
    return 1
  }
  case $kind in
    tree)
      check_mounts "$target" || return 1
      rm -rf --one-file-system -- "$leaf" ;;
    empty)
      rmdir --ignore-fail-on-non-empty -- "$leaf" || return 1
      if [[ -d $leaf ]]; then printf '  保留非空目录：%s\n' "$target"; fi ;;
    file) rm -f -- "$leaf" ;;
    *) return 1 ;;
  esac
}

remove_object() {
  # Zsh 的 EXIT 陷阱中子 shell 可能吞掉失败状态。直接调用并保存返回值，
  # 然后离开下一步可能被删除的父目录。安装和卸载均使用绝对路径。
  local rc=0
  remove_from_parent "$@" || rc=$?
  cd / || return 1
  return "$rc"
}

# src/uninstall/objects.sh
process_objects() {
  local action=$1 kind identity target label
  while IFS= read -r -d '' kind; do
    IFS= read -r -d '' identity && IFS= read -r -d '' target || die '安装记录被截断'
    [[ $target == /* && $target != / ]] || die '安装记录中的路径无效'
    if [[ ! -e $target && ! -L $target ]]; then continue; fi
    [[ -n $identity && $(object_identity "$target") == "$identity" ]] ||
      die "对象已被替换：$target"
    # 旧记录把新建账户的整个主目录标为 tree，也只允许清理空目录。
    if [[ $kind == tree && $target == "$account_home" ]]; then kind=empty; fi
    case $kind in
      tree|empty) check_mounts "$target" ;;
      file|account-home) ;;
      *) die '无法识别安装记录中的对象';;
    esac
    if [[ $action == check ]]; then
      case $kind in
        tree) label='删除目录及其内容' ;;
        empty) label='仅在目录为空时移除' ;;
        file) label='删除文件' ;;
        account-home) label='核对账户主目录' ;;
      esac
      printf '  %s：%s\n' "$label" "$target"
    elif [[ $kind != account-home ]]; then
      remove_object "$kind" "$identity" "$target"
    fi
  done < "$record/objects"
}

# src/shared/profile.sh
# 以 dmdba 在同一文件系统解包，成功后再原子替换登录配置。
restore_profile_archive() {
  runuser -u dmdba -- bash -c '
    set -eu
    cd -- "$1"
    tmp=$(mktemp -d .dm8-profile.XXXXXXXX)
    cleanup() { rm -rf -- "$tmp"; }
    trap cleanup EXIT
    tar -C "$tmp" -xpf - .bash_profile
    [[ -f $tmp/.bash_profile && ! -L $tmp/.bash_profile ]]
    mv -fT -- "$tmp/.bash_profile" .bash_profile
  ' bash "$1" < "$record/profile.tar"
}

# src/uninstall/profile.sh
check_profile() {
  [[ -f $record/restore-profile && ! -f $record/profile-restored ]] || return 0
  local profile=$account_home/.bash_profile current=absent original=absent installed=absent
  profile_restored=0
  if (( has_profile_backup )); then
    original=$(runuser -u dmdba -- tar -xOf - .bash_profile < "$record/profile.tar" | sha256sum) ||
      die '无法读取账户配置备份'
    original=${original%% *}
  fi
  if [[ -e $profile || -L $profile ]]; then
    [[ -f $profile && ! -L $profile ]] || die "账户配置已改变：$profile"
    current=$(runuser -u dmdba -- sha256sum -- "$profile")
    current=${current%% *}
  fi
  if [[ -f $record/profile.sha256 ]]; then installed=$(cat "$record/profile.sha256"); fi
  # 只有已恢复到备份内容时才跳过重试，保留中断后用户写入的新配置。
  if [[ -f $record/restoring-profile && $current == "$original" ]]; then
    profile_restored=1
  else
    [[ $current == "$installed" ]] || die "账户配置已改变：$profile"
  fi
}

restore_profile() {
  [[ -f $record/restore-profile && ! -f $record/profile-restored ]] || return 0
  check_profile
  if (( ! profile_restored )); then
    : > "$record/restoring-profile"
    if (( has_profile_backup )); then
      restore_profile_archive "$account_home"
    else
      runuser -u dmdba -- rm -f -- "$account_home/.bash_profile"
    fi
  fi
  if [[ -f $record/version ]]; then
    : > "$record/profile-restored"
  else
    rm -- "$record/restore-profile"
  fi
}

# src/uninstall/main.sh
main() {
  parse_args "$@"
  (( EUID == 0 )) || die '读取安装记录需要 root'
  exec 9</run/lock
  flock -n 9 || die '另一个安装或卸载进程正在运行'
  read_record
  check_instance
  check_account
  check_shared_services
  preview_services
  printf '\n【文件与账户处理】\n'
  process_objects check
  check_profile
  if [[ -f $record/auth-group ]]; then echo '  撤销安装时添加的认证组成员：dmdba'; fi
  if (( remove_auth_group )); then echo '  删除安装时创建的认证组：dmdba'; fi
  if [[ -f $record/remove-user ]]; then echo '  删除安装时创建的用户：dmdba'; fi
  if [[ -f $record/remove-group ]]; then echo '  删除安装时创建的组：dinstall'; fi
  if [[ -f $record/restore-profile && ! -f $record/profile-restored ]]; then printf '  恢复安装前的配置：%s/.bash_profile\n' "$account_home"; fi
  if [[ $mode == --check ]]; then
    printf '\n【预检完成】本次仅预览。核对以上范围后，使用 --yes 永久删除本次安装的软件和数据库。\n'
    return
  fi
  : > "$record/removing"
  printf '\n【正在卸载】实例 %s，数据库 %s\n' "$instance" "$db"
  stop_services
  verify_record
  check_instance
  check_account
  check_shared_services
  process_objects check > /dev/null
  check_profile
  remove_services
  echo '  正在清理安装文件并处理账户配置……'
  restore_profile
  : > "$record/removing-files"
  process_objects remove
  remove_accounts
  rm -rf -- "$record"
  printf '\n【卸载完成】实例 %s（数据库 %s）的安装资源已清理。\n' "$instance" "$db"
}

{
  main "$@"
} </dev/null
