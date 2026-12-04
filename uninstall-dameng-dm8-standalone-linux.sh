#!/usr/bin/env bash
# 单机开发环境。整段输入解析完成后才执行，避免截断的下载开始停服。

set -eu
script_name=$0

die() {
  printf '%s\n' "$*" >&2
  exit 1
}

usage() {
  echo "用法：sudo bash $script_name [--check | --yes]"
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

resolve_instance() {
  local account account_home valid_name

  [[ $(uname -s) == Linux ]] || die '仅支持使用 systemd 的 Linux 开发机。'
  instance=${INSTANCE_NAME:-DMSERVER}
  db=${DB_NAME:-DAMENG}
  valid_name='^[A-Za-z][A-Za-z0-9_]{0,31}$'
  [[ $instance =~ $valid_name && $db =~ $valid_name ]] || die '实例名或库名无效。'

  account=$(getent passwd dmdba) || die '找不到 dmdba 账户。'
  account_home=$(printf '%s\n' "$account" | cut -d: -f6)
  [[ $account_home == /* && $(id -u dmdba) != 0 ]] || die 'dmdba 账户异常。'

  home=$(realpath -e -- "${DM_INSTALL_DIR:-$account_home/dmdbms}") || die '软件目录不存在。'
  data=$(realpath -e -- "${DM_DATA_DIR:-$home/data}") || die '数据目录不存在。'
  ini=$data/$db/dm.ini
  unit=DmService$instance.service
}

lock_for_uninstall() {
  (( EUID == 0 )) || die '执行卸载需要 root。'
  # 与安装脚本共用同一把锁，避免安装和卸载同时修改服务或软件目录。
  exec 9>/run/lock/install-dm8.lock
  flock -n 9 || die '另一个安装或卸载进程正在运行。'
}

check_instance_config() {
  [[ -x $home/uninstall.sh && -f $home/bin/dmserver && -s $ini ]] || die "请核对安装目录、数据目录和库名：$home，$ini"
  awk -F= -v name="$instance" '
    toupper($1) ~ /^[[:space:]]*INSTANCE_NAME[[:space:]]*$/ {
      sub(/[;#].*/, "", $2); gsub(/[[:space:]]/, "", $2); if ($2 == name) found=1
    }
    END {exit !found}
  ' "$ini" || die "配置中的 INSTANCE_NAME 与 $instance 不符。"
}

check_shared_services() {
  local installed loaded other

  # DmAPService 和软件由本机各实例共享。检查已安装及仅加载的服务。
  installed=$(systemctl list-unit-files --no-legend --no-pager 'Dm*.service')
  loaded=$(systemctl list-units --all --plain --no-legend --no-pager 'Dm*.service')
  other=$(printf '%s\n' "$installed" "$loaded" | awk -v unit="$unit" '$1 ~ /^Dm.*\.service$/ && $1 != unit && $1 != "DmAPService.service" {print $1}')
  [[ -z $other ]] || die "检测到其他达梦服务，请核对共享安装：$other"
}

inspect_unit() {
  local name=$1 state fragment start

  state=$(systemctl show -p LoadState "$name") || [[ $state == LoadState=not-found ]] || return 1
  # 已注销的服务返回空路径，后续可以继续处理另一项服务。
  [[ $state != LoadState=not-found ]] || return 0
  [[ $state == LoadState=loaded ]] || die "无法核对服务状态：$name"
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

preview_services() {
  server_file=$(inspect_unit "$unit") || die "无法检查 $unit"
  ap_file=$(inspect_unit DmAPService.service) || die '无法检查 DmAPService'
  printf '实例配置：%s\n软件目录：%s\n将注销的服务：%s %s\n' "$ini" "$home" "${server_file:-（实例服务已注销）}" "${ap_file:-（辅助服务已注销）}"
}

remove_services() {
  local file name state

  for file in "$server_file" "$ap_file"; do
    [[ -n $file ]] || continue
    name=${file##*/}
    systemctl stop "$name"
    systemctl disable "$name"
    rm -f -- "$file"
    systemctl daemon-reload
    state=$(systemctl show -p LoadState "$name") || [[ $state == LoadState=not-found ]]
    [[ $state == LoadState=not-found ]] || die "服务注销失败：$name"
  done
}

uninstall_software() {
  cd -- "$home"
  printf 'y\n' | runuser -u dmdba -- ./uninstall.sh -i
  # 厂商卸载结束后，分别核实服务程序已移除、原实例配置仍在。
  [[ ! -e $home/bin/dmserver ]] || die '卸载程序结束，但 dmserver 仍然存在。请检查厂商卸载输出。'
  [[ -s $ini ]] || die "卸载后未找到原实例配置：$ini"
  printf '软件已卸载。实例配置：%s\n' "$ini"
}

main() {
  parse_args "$@"
  resolve_instance
  if [[ $mode == --yes ]]; then
    lock_for_uninstall
  fi

  check_instance_config
  check_shared_services
  preview_services
  if [[ $mode == --check ]]; then
    echo '预检完成。确认数据已备份后，用 --yes 停服并卸载软件。'
    return 0
  fi

  remove_services
  uninstall_software
}

{
  main "$@"
} </dev/null
