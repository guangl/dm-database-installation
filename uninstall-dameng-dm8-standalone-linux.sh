#!/usr/bin/env bash
# 单机开发环境专用，禁止用于生产环境。完整解析末尾的命令组后才执行。
# 由 scripts/build.rb 生成。请修改 src/ 下的源码后重新生成。

# --- src/shared.sh ---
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

# --- src/uninstall/cli.sh ---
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

# --- src/uninstall/record.sh ---
select_record() {
  record=$registry
  secondary=0
  if [[ -n ${INSTANCE_NAME:-} ]]; then
    [[ $INSTANCE_NAME =~ $instance_name_pattern ]] || die '实例名无效'
    if [[ -d $registry/$INSTANCE_NAME.install ]]; then
      record=$registry/$INSTANCE_NAME.install
      secondary=1
    fi
  fi
  if (( ! secondary )); then
    local child
    if [[ -n ${ZSH_VERSION:-} ]]; then setopt localoptions nonomatch; fi
    for child in "$registry"/*.install; do
      [[ ! -e $child ]] || die "请先卸载依赖共享服务的实例：${child##*/}"
    done
  fi
}

read_record() {
  select_record
  [[ -d $record && ! -L $record && $(stat -c '%u:%a' "$record") == 0:700 ]] ||
    die '缺少可信的安装记录。旧版安装请按 README 核对后手动卸载。'
  [[ -f $record/complete ]] || die "安装记录不完整：$record"
  verify_record_checksum "$record" || die '安装记录校验失败'
  read_layout "$record" || die '安装布局不完整'
  [[ ${INSTANCE_NAME:-$instance} == "$instance" && ${DB_NAME:-$db} == "$db" &&
     $(realpath -m -- "${DM_INSTALL_DIR:-$home}") == "$home" &&
     $(realpath -m -- "${DM_DATA_DIR:-$data}") == "$data" ]] || die '参数与安装记录不符'
  unit=DmService$instance.service
}

check_instance_config() {
  # 卸载中断后配置文件可能已被删除。
  [[ ! -f $record/removing ]] || return 0
  awk -F= -v name="$instance" '
    toupper($1) ~ /^[[:space:]]*INSTANCE_NAME[[:space:]]*$/ {
      sub(/[;#].*/, "", $2); gsub(/[[:space:]]/, "", $2); if ($2 == name) found=1
    }
    END {exit !found}
  ' "$data/$db/dm.ini" || die '实例配置与安装记录不符'
}

# --- src/uninstall/account.sh ---
check_auth_group() {
  local auth_gid saved_auth_gid
  remove_auth_group=0
  [[ -f $record/auth-group ]] || return 0

  { IFS= read -r saved_auth_gid && IFS= read -r remove_auth_group; } < "$record/auth-group" || die '认证组记录不完整'
  [[ $saved_auth_gid =~ ^[0-9]+$ && $remove_auth_group == [01] ]] || die '认证组记录无效'
  auth_gid=$(getent group dmdba | cut -d: -f3) || auth_gid=''
  if [[ -n $auth_gid || ! -f $record/removing ]]; then
    [[ -n $auth_gid && $auth_gid == "$saved_auth_gid" ]] || die 'dmdba 认证组已改变'
  fi
  if (( remove_auth_group )) && [[ -n $auth_gid ]]; then
    [[ -z $(getent group dmdba | cut -d: -f4 | tr ',' '\n' | grep -vx dmdba) &&
       -z $(getent passwd | awk -F: -v gid="$auth_gid" '$4==gid {print $1}') ]] || die 'dmdba 认证组已有其他用户'
  fi
}

check_account() {
  local current saved gid
  saved=$(cat "$record/account")
  current=$(getent passwd dmdba) || current=''
  if [[ -n $current || ! -f $record/removing ]]; then
    [[ -n $current && $current == "$saved" ]] || die 'dmdba 账户已改变'
  fi
  gid=$(getent group dinstall | cut -d: -f3) || gid=''
  if [[ -n $gid || ! -f $record/removing ]]; then
    [[ -n $gid && $gid == "$(cat "$record/gid")" ]] || die 'dinstall 组已改变'
  fi
  check_auth_group
  if [[ -f $record/remove-group && -n $gid ]]; then
    [[ -z $(getent group dinstall | cut -d: -f4 | tr ',' '\n' | grep -vx dmdba) &&
       -z $(getent passwd | awk -F: -v gid="$gid" '$4==gid && $1!="dmdba" {print $1}') ]] ||
      die 'dinstall 组已有其他用户'
  fi
}

check_profile() {
  [[ -f $record/restore-profile ]] || return 0
  [[ ! -e $record/restoring-profile ]] || return 0
  local profile=$account_home/.bash_profile hash
  if [[ -f $record/profile.sha256 ]]; then
    [[ -f $profile && ! -L $profile ]] || die "账户配置已改变：$profile"
    hash=$(runuser -u dmdba -- sha256sum -- "$profile")
    [[ ${hash%% *} == "$(cat "$record/profile.sha256")" ]] || die "账户配置已改变：$profile"
  else
    [[ ! -e $profile && ! -L $profile ]] || die "账户配置已改变：$profile"
  fi
}

restore_profile() {
  [[ -f $record/restore-profile ]] || return 0
  : > "$record/restoring-profile"
  restore_login_profile "$record" "$account_home"
  rm -- "$record/restore-profile"
}

preview_account() {
  if [[ -f $record/auth-group ]]; then echo '  撤销安装时添加的认证组成员：dmdba'; fi
  if (( remove_auth_group )); then echo '  删除安装时创建的认证组：dmdba'; fi
  if [[ -f $record/remove-user ]]; then echo '  删除安装时创建的用户：dmdba'; fi
  if [[ -f $record/remove-group ]]; then echo '  删除安装时创建的组：dinstall'; fi
  if [[ -f $record/restore-profile ]]; then printf '  恢复安装前的配置：%s/.bash_profile\n' "$account_home"; fi
}

remove_account() {
  if [[ -f $record/auth-group ]] && getent passwd dmdba >/dev/null && [[ " $(id -Gn dmdba) " == *" dmdba "* ]]; then
    gpasswd -d dmdba dmdba
  fi
  if (( remove_auth_group )) && getent group dmdba >/dev/null; then groupdel dmdba; fi
  if [[ -f $record/remove-user ]] && getent passwd dmdba >/dev/null; then userdel dmdba; fi
  if [[ -f $record/remove-group ]] && getent group dinstall >/dev/null; then groupdel dinstall; fi
}

# --- src/uninstall/services.sh ---
check_shared_services() {
  local installed loaded other service start

  # DmAPService 和软件由本机各实例共享。检查已安装及仅加载的服务。
  installed=$(systemctl list-unit-files --no-legend --no-pager 'Dm*.service')
  loaded=$(systemctl list-units --all --plain --no-legend --no-pager 'Dm*.service')
  other=$(printf '%s\n' "$installed" "$loaded" | awk -v unit="$unit" '$1 ~ /^Dm.*\.service$/ && $1 != unit && $1 != "DmAPService.service" {print $1}')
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

inspect_unit() {
  local name=$1 state fragment start

  state=$(unit_state "$name") || return 1
  # 已注销的服务返回空路径，后续可以继续处理另一项服务。
  [[ $state != not-found ]] || return 0
  [[ $state == loaded ]] || die "无法核对服务状态：$name"
  # 先核对服务程序属于本次安装，再核对单元文件路径；通过两项检查才允许删除该文件。
  start=$(systemctl show -p ExecStart "$name") || return 1
  [[ $start == *"{ path=$home/bin/${name%.service} ;"* ]] || die "服务启动路径与安装目录不符：$name"
  fragment=$(systemctl show -p FragmentPath "$name") || return 1
  fragment=${fragment#FragmentPath=}
  case $fragment in
    "/usr/lib/systemd/system/$name"|"/lib/systemd/system/$name"|"/etc/systemd/system/$name") ;;
    *) die "无法识别服务文件：$fragment" ;;
  esac
  printf '%s' "$fragment"
}

inspect_services() {
  server_file=$(inspect_unit "$unit") || die "无法检查 $unit"
  ap_file=''
  if (( ! secondary )); then
    ap_file=$(inspect_unit DmAPService.service) || die '无法检查 DmAPService'
  fi
}

preview_unit() {
  local name=$1 file=$2
  if [[ -n $file ]]; then
    printf '  停止并注销：%s\n' "$file"
  else
    printf '  已注销：%s\n' "$name"
  fi
}

preview_services() {
  printf '\n【服务处理】\n'
  preview_unit "$unit" "$server_file"
  if (( secondary )); then
    echo '  保留共享服务：DmAPService.service'
  else
    preview_unit DmAPService.service "$ap_file"
  fi
}

remove_services() {
  local file name state

  for file in "$server_file" "$ap_file"; do
    [[ -n $file ]] || continue
    name=${file##*/}
    printf '  正在停止并注销：%s\n' "$name"
    systemctl stop "$name"
    systemctl disable "$name"
    rm -f -- "$file"
    systemctl daemon-reload
    state=$(unit_state "$name") && [[ $state == not-found ]] || die "服务注销失败：$name"
  done
}

# --- src/uninstall/objects.sh ---
check_mounts() {
  local target=$1 id parent device root_name name rest
  while read -r id parent device root_name name rest; do
    printf -v name '%b' "$name"
    [[ $name != "$target" && $name != "$target/"* ]] || die "目录含有挂载：$name"
  done < /proc/self/mountinfo
}

# 固定父目录后再核对并操作叶节点，避免祖先目录改名后解析到别处。
remove_object() (
  local kind=$1 identity=$2 target=$3 leaf=${3##*/} parent
  cd -P -- "$(dirname -- "$target")"
  parent=$(pwd -P)
  [[ ${parent%/}/$leaf == "$target" && ! -L $leaf &&
     $(object_identity "$leaf") == "$identity" ]] || die "对象已改变：$target"
  case $kind in
    tree) rm -rf --one-file-system -- "$leaf" ;;
    empty) rmdir -- "$leaf" ;;
    file) rm -f -- "$leaf" ;;
  esac
)

preview_object() {
  local kind=$1 target=$2 label
  case $kind in
    tree) label='删除目录及其内容' ;;
    empty) label='移除空目录' ;;
    file) label='删除文件' ;;
    account-home) label='核对账户主目录' ;;
  esac
  printf '  %s：%s\n' "$label" "$target"
}

process_objects() {
  local action=$1 kind identity target
  while IFS= read -r -d '' kind; do
    IFS= read -r -d '' identity && IFS= read -r -d '' target || die '安装记录被截断'
    [[ $target == /* && $target != / ]] || die '安装记录中的路径无效'
    if [[ ! -e $target && ! -L $target ]]; then continue; fi
    [[ $(realpath -e -- "$target") == "$target" && $(object_identity "$target") == "$identity" ]] ||
      die "对象已被替换：$target"
    case $kind in
      tree|empty) check_mounts "$target" ;;
      file|account-home) ;;
      *) die '无法识别安装记录中的对象';;
    esac
    case $action in
      preview) preview_object "$kind" "$target" ;;
      check) ;;
      remove)
        if [[ $kind != account-home ]]; then
          remove_object "$kind" "$identity" "$target"
        fi ;;
      *) die "未知的文件操作：$action" ;;
    esac
  done < "$record/objects"
}

# --- src/uninstall/main.sh ---
preview_uninstall() {
  read_record
  check_instance_config
  check_account
  check_shared_services
  inspect_services
  printf '【卸载目标】\n  实例名称：%s\n  数据库名：%s\n  软件目录：%s\n  数据目录：%s\n  实例配置：%s\n' \
    "$instance" "$db" "$home" "$data" "$data/$db/dm.ini"
  preview_services
  printf '\n【文件与账户处理】\n'
  process_objects preview
  check_profile
  preview_account
}

execute_uninstall() {
  : > "$record/removing"
  printf '\n【正在卸载】实例 %s，数据库 %s\n' "$instance" "$db"
  remove_services
  # 停服后复查全部路径，再恢复登录配置并逐项清理。
  process_objects check
  echo '  正在清理安装文件并处理账户配置……'
  restore_profile
  process_objects remove
  remove_account
  rm -rf -- "$record"
  printf '\n【卸载完成】实例 %s（数据库 %s）的安装资源已清理。\n' "$instance" "$db"
}

main() {
  parse_args "$@"
  (( EUID == 0 )) || die '读取安装记录需要 root'
  acquire_lock '另一个安装或卸载进程正在运行'
  preview_uninstall
  if [[ $mode == --yes ]]; then
    execute_uninstall
  else
    printf '\n【预检完成】本次仅预览。核对以上范围后，使用 --yes 永久删除本次安装的软件和数据库。\n'
  fi
}

{
  main "$@"
} </dev/null
