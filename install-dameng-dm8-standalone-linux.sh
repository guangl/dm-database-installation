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

# --- src/install/cli.sh ---
set +x
# 保留原始标准错误。安装输出重定向到日志后，report 仍可向终端显示进度。
exec 3>&2
install_log=''
stage='预检'
digits='^[0-9]+$'
rollback_armed=0

# 可直接修改默认值，或以 sudo env 传入同名变量。
DM_INSTALL_DIR=${DM_INSTALL_DIR:-}    # 留空使用 dmdba 主目录下的 dmdbms
DM_DATA_DIR=${DM_DATA_DIR:-}          # 留空使用软件目录下的 data
DB_NAME=${DB_NAME:-DAMENG}
INSTANCE_NAME=${INSTANCE_NAME:-DMSERVER}
PORT_NUM=${PORT_NUM:-5236}
CHARSET=${CHARSET:-1}                # 0 GB18030，1 UTF-8
AUTO_ADJ_PARA=${AUTO_ADJ_PARA:-0}     # 0 关闭 INI 参数自动调优，1 开启
CASE_SENSITIVE=${CASE_SENSITIVE:-Y}  # Y 或 N
readonly PAGE_SIZE=32                # 固定 32 KB
readonly EXTENT_SIZE=32              # 固定每簇 32 页
LOG_SIZE=${LOG_SIZE:-}               # MB，留空采用安装介质默认值

report() {
  printf '%s\n' "$@" >&3
  if [[ -n $install_log ]]; then
    printf '%s\n' "$@" >> "$install_log"
  fi
}

die() {
  report "$*"
  exit 1
}

parse_args() {
  local original_count=$#

  check_only=0
  force=0
  while (( $# )); do
    case $1 in
      --check) check_only=1 ;;
      --force) force=1 ;;
      --)
        shift
        break ;;
      -*) die "未知选项：$1（支持 --check 和 --force）" ;;
      *) break ;;
    esac
    shift
  done
  option_count=$((original_count - $#))
}

open_install_log() {
  if (( ! check_only )) && (( EUID == 0 )) && [[ -z $install_log ]] &&
     command -v date >/dev/null && command -v mktemp >/dev/null &&
     command -v uname >/dev/null && [[ $(uname -s) == Linux ]]; then
    install_log=$(mktemp --suffix=.log "/var/log/dm8-install-$(date +%Y%m%d)-XXXXXXXX")
    printf '本次安装日志（含初始密码）：%s\n' "$install_log" >&2
    exec >> "$install_log" 2>&1
    printf '安装开始：%s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"
  fi
}

validate_settings() {
  local valid_port valid_log

  [[ $# -le 1 ]] || die "用法：$script_name [--check] [--force] [DMInstall.bin 或 ISO 路径]"
  valid_port='^[1-9][0-9]{0,4}$'
  [[ $DB_NAME =~ $instance_name_pattern && $INSTANCE_NAME =~ $instance_name_pattern ]] || die "库名和实例名须以字母开头，只含字母、数字、下划线，最多 32 字符"
  [[ $PORT_NUM =~ $valid_port ]] && (( PORT_NUM <= 65535 )) || die "端口应为 1–65535"
  # 建库时会把该值写入 dminit 控制文件。本脚本只接受 0（GB18030）和 1（UTF-8）。
  [[ $CHARSET == [01] ]] || die "CHARSET 仅支持 0（GB18030）或 1（UTF-8）"
  [[ $AUTO_ADJ_PARA == [01] ]] || die "AUTO_ADJ_PARA 应为 0 或 1"
  [[ $CASE_SENSITIVE == [YN] ]] || die "CASE_SENSITIVE 应为 Y 或 N"

  if [[ -n $LOG_SIZE ]]; then
    valid_log='^[1-9][0-9]{2,3}$'
    [[ $LOG_SIZE =~ $valid_log ]] && (( LOG_SIZE >= 256 && LOG_SIZE <= 8192 )) || die "LOG_SIZE 应为 256–8192 MB"
  fi
}

report_install_target() {
  report '' '【安装目标】' \
    "  主机平台：$os_id${version:+ $version} / $cpu" \
    "  安装介质：$image" \
    "  数据库名：$DB_NAME" \
    "  实例名称：$INSTANCE_NAME" \
    "  监听端口：$PORT_NUM" \
    "  软件目录：$home" \
    "  数据目录：$data"
}

report_instance() {
  # 凭据只追加到本次安装的私有日志。
  printf '\n[本次安装生成的初始密码（明文）]\nSYSDBA=%s\nSYSAUDITOR=%s\n' "$dba" "$auditor" >> "$install_log"
  report '' '【连接与维护】' \
    "  操作系统登录：sudo -H -u dmdba /bin/bash -l" \
    "  加载本实例环境：$env_command" \
    "  本机认证登录：disql /@localhost:$PORT_NUM as sysdba" \
    "  本机连接：127.0.0.1:$PORT_NUM" \
    "  服务状态：systemctl status $unit" \
    "  配置文件：$ini" \
    "  初始密码文件：$credentials（首次登录请改密）" \
    "  安装日志：$install_log（含初始密码）"
}

# --- src/install/platform.sh ---
read_os_release() {
  local release

  [[ -r /etc/os-release ]] || die "无法读取 /etc/os-release"
  # 子 shell 隔离系统发行版变量，也避免读取调用者传入的 ID。
  os_info=$(unset ID VERSION_ID VERSION PRETTY_NAME; . /etc/os-release
    printf '%s|%s|%s' "${ID:-}" "${VERSION_ID:-}" "${VERSION:-} ${PRETTY_NAME:-}")
  os_id=${os_info%%|*}
  release=${os_info#*|}
  version=${release%%|*}
  version=${version#V}
  major=${version%%.*}
}

detect_platform() {
  local kernel

  kernel=$(uname -s)
  cpu=$(uname -m)
  [[ $kernel == Linux ]] || die "当前平台 $kernel/${cpu}；此安装脚本仅支持 Linux。"
  printf '检测平台：%s %s，内核 %s，CPU %s\n' "$os_id" "$version" "$(uname -r)" "$cpu"
  case $os_id in
    rhel|centos) platform="rh$major" ;;
    arch)
      [[ $cpu == x86_64 ]] || die "Arch 的 CentOS 兼容介质仅适用于 x86_64"
      platform=arch ;;
    kylin) platform="kylin$major" ;;
    debian|ubuntu|uos|openeuler) platform="$os_id$version" ;;
    *) die "脚本尚无 $os_id $version 的介质匹配规则，已停止。" ;;
  esac
  [[ ( -n $version || $os_id == arch ) && $(getconf LONG_BIT) == 64 ]] || die "需要可识别的发行版本和 64 位用户空间"
  case $cpu in
    x86_64|aarch64|loongarch64) ;;
    *) die "脚本尚无 $cpu 的 DM8 介质匹配规则" ;;
  esac
}

select_package_manager() {
  local manager
  local -a managers

  case $os_id in
    debian|ubuntu) managers=(apt) ;;
    centos) managers=(yum dnf) ;;
    rhel|openeuler) managers=(dnf yum) ;;
    arch) managers=(pacman) ;;
    uos) managers=(apt dnf yum) ;;
    kylin) managers=(dnf yum apt) ;;
    *) die "脚本尚无 $os_id $version 的介质匹配规则，已停止。" ;;
  esac
  package_manager=
  for manager in "${managers[@]}"; do
    [[ -n $package_manager ]] || package_manager=$manager
    if command -v "$manager" >/dev/null; then
      package_manager=$manager
      break
    fi
  done

  awk_package=gawk
  libc_package=glibc-common
  account_package=shadow-utils
  iproute_package=iproute
  util_core_package=util-linux
  mount_package=util-linux
  case $package_manager in
    apt)
      awk_package=mawk
      libc_package=libc-bin
      account_package=passwd
      iproute_package=iproute2
      mount_package=mount ;;
    pacman)
      libc_package=glibc
      account_package=shadow
      iproute_package=iproute2 ;;
  esac
  if [[ $os_id == rhel || $os_id == centos ]] && [[ $major =~ $digits ]] && (( major >= 9 )); then
    util_core_package=util-linux-core
    mount_package=util-linux-core
  fi
}

ensure_dependencies() {
  local spec package tool missing_count=0
  local -a missing=() packages=()

  for spec in "$@"; do
    package=${spec%%:*}
    tool=${spec#*:}
    command -v "$tool" >/dev/null && continue
    missing+=("$tool")
    missing_count=$((missing_count + 1))
    case " ${packages[*]:-} " in
      *" $package "*) ;;
      *) packages+=("$package") ;;
    esac
    report "缺少命令 $tool（软件包 $package）"
  done
  (( missing_count )) || return 0
  (( ! check_only )) || die "依赖预检未通过，请使用 $package_manager 安装上述软件包后复查"
  command -v "$package_manager" >/dev/null || die "找不到软件包管理器 $package_manager，请先安装上述软件包"

  stage='安装系统依赖'
  report "正在通过 $package_manager 安装：${packages[*]}"
  case $package_manager in
    apt) DEBIAN_FRONTEND=noninteractive apt install -y "${packages[@]}" ;;
    pacman) pacman -S --needed --noconfirm "${packages[@]}" ;;
    *) "$package_manager" install -y "${packages[@]}" ;;
  esac
  for tool in "${missing[@]}"; do
    command -v "$tool" >/dev/null || die "安装依赖后仍找不到命令 $tool，请检查 PATH 和软件包"
  done
}

check_base_dependencies() {
  local tool
  local -a dependencies=(
    "${awk_package}:awk" "${libc_package}:getconf" "${libc_package}:getent" "${iproute_package}:ss"
    "${util_core_package}:flock" util-linux:runuser
    bash:bash grep:grep sed:sed tar:tar
  )
  for tool in useradd usermod userdel groupadd groupdel gpasswd; do
    dependencies+=("${account_package}:$tool")
  done
  for tool in cat chmod chown cut date df dirname env head id mkdir mktemp mv nproc od realpath rm rmdir sha256sum sleep stat tr uname; do
    dependencies+=("coreutils:$tool")
  done
  if (( $# == 0 )); then
    dependencies+=(curl:curl)
  fi
  ensure_dependencies "${dependencies[@]}"
}

check_mount_dependencies() {
  ensure_dependencies "${mount_package}:mount" "${mount_package}:umount" "${util_core_package}:mountpoint"
}

# --- src/install/catalog.sh ---
catalog=https://raw.githubusercontent.com/guangl/dm-database-installation/media-catalog/catalog.tsv

fetch() {
  curl --fail --silent --show-error --proto '=https' --connect-timeout 15 --retry 2 "$@"
}

catalog_product() {
  local product model_text
  case $cpu in
    x86_64) product=X86 ;;
    aarch64|loongarch64)
      model_text=$(LC_ALL=C lscpu)
      case $model_text in
        *[Kk]unpeng*920*) product=鲲鹏920 ;;
        *[Pp]hytium*2000*) product=飞腾2000 ;;
        *5000*)
          [[ $cpu == loongarch64 ]] || return 1
          product=龙芯5000 ;;
        *) die "无法从 CPU 型号匹配官方开发版" ;;
      esac ;;
  esac
  printf '%s' "$product"
}

fetch_catalog() {
  local snapshot
  # 主地址传输中断时，丢弃不完整内容，只使用备用地址的完整响应。
  if ! snapshot=$(fetch --retry 0 --max-time 10 "$catalog"); then
    snapshot=$(fetch --max-time 15 -H 'Accept: application/vnd.github.raw+json' \
      'https://api.github.com/repos/guangl/dm-database-installation/contents/catalog.tsv?ref=media-catalog') || return 1
  fi
  printf '%s\n' "$snapshot"
}

match_catalog() {
  LC_ALL=C awk -F '\t' -v cpu="$1" -v primary="$2" -v fallback="$3" '
    tolower($1) == tolower(cpu) {
      if (NF != 3) { invalid = 1; next }
      key = tolower($2)
      count[key]++
      urls[key] = $3
    }
    END {
      key = tolower(primary)
      if (!count[key] && fallback != "") key = tolower(fallback)
      url = urls[key]
      if (invalid || count[key] != 1 || url !~ /^https:\/\/download[.]dameng[.]com\/eco\/adapter\/DM8\/[A-Za-z0-9._\/-]+$/ || index(url, "..")) exit 1
      print url
    }'
}

resolve_download() {
  local product os_label fallback_label=''
  product=$(catalog_product) || return 1
  case $os_id in
    debian)
      os_label=debian$version
      if [[ $cpu == x86_64 ]]; then
        os_label=rhel7
        fallback_label=CentOS7
      fi ;;
    arch)
      os_label=CentOS7
      fallback_label=rhel7 ;;
    rhel) os_label=rhel$major ;;
    centos) os_label=CentOS$major ;;
    ubuntu) os_label=Ubuntu$major ;;
    uos) os_label="uos$major" ;;
    kylin)
      os_label=kylin$major
      local release_text
      release_text="$os_info $(cat /etc/kylin-release 2>/dev/null || true)"
      local service_pack
      service_pack=$(printf '%s' "$release_text" | tr '[:lower:]' '[:upper:]' | grep -oE 'SP[0-9]+' | head -1) || service_pack=''
      if [[ -n $service_pack ]]; then
        os_label="$os_label$service_pack"
      fi ;;
    *) os_label="$os_id$version" ;;
  esac
  fetch_catalog | match_catalog "$product" "$os_label" "$fallback_label"
}

# --- src/install/media.sh ---
select_online_media() {
  url=$(resolve_download) || die "无法为当前主机解析达梦官方开发版下载地址"
  image=${url##*/}
  case $image in
    *.[zZ][iI][pP]) media_type=zip ;;
    *.[iI][sS][oO]) media_type=iso ;;
    DMInstall.bin) media_type=bin ;;
    *) die "未知的官方介质格式：$image" ;;
  esac
  download_bytes=$(fetch --head "$url" | awk 'tolower($1)=="content-length:" {gsub(/\r/,"",$2); n=$2} END {print n}')
  [[ $download_bytes =~ ^[1-9][0-9]*$ ]] || die "无法核实官方介质大小：$url"
  printf '官方介质：%s（%s 字节）\n' "$url" "$download_bytes"
}

select_local_media() {
  local source_device
  media=$(realpath -- "$1") || die "找不到安装介质：$1"
  [[ -f $media && -r $media ]] || die "无法读取安装介质：$media"
  case $media in
    *.[iI][sS][oO])
      media_type=iso
      image=${media##*/} ;;
    *)
      ensure_dependencies "${util_core_package}:findmnt"
      source_device=$(findmnt -n -o SOURCE -T "$media") || die "无法识别安装介质所在的挂载点"
      if [[ $source_device == /dev/loop* && -r /sys/class/block/${source_device##*/}/loop/backing_file ]]; then
        IFS= read -r image < "/sys/class/block/${source_device##*/}/loop/backing_file"
      fi ;;
  esac
  if [[ -z $image || $image != [dD][mM]8_* ]]; then
    image=${DM_MEDIA_NAME:-}
  fi
  [[ -n $image ]] || die "无法推断介质目标平台；请用 DM_MEDIA_NAME 指定原始 DM8 ISO 或 ZIP 文件名。"
}

select_media() {
  media=''
  url=''
  download_bytes=0
  media_type=bin
  image=''
  if (( $# == 0 )); then
    select_online_media
  else
    select_local_media "$1"
  fi
}

check_media_os() {
  local target=$1 os_tag=${1%%_*} expected=$platform sp release_text sp_pattern
  case "$os_id/$os_tag" in
    debian/rh6|debian/rh7|debian/centos7|arch/rh7|arch/centos7)
      if [[ $cpu == x86_64 ]]; then
        expected=$os_tag
        printf '%s x86_64 使用兼容介质：%s\n' "$os_id" "$os_tag"
      fi ;;
    centos/centos"$major"|ubuntu/ubuntu"$major") expected=$os_tag ;;
  esac
  [[ $os_tag == "$expected" ]] || die "介质系统 $os_tag 与当前系统 $platform 不匹配"
  case $target in
    *_sp*_64.*)
      sp=${target#*_}; sp=${sp%%_*}
      release_text=$(printf '%s' "$os_info" | tr '[:upper:]' '[:lower:]')
      if [[ -r /etc/kylin-release ]]; then
        release_text="$release_text $(tr '[:upper:]' '[:lower:]' </etc/kylin-release)"
      fi
      sp_pattern="(^|[^a-z0-9])${sp}([^0-9]|$)"
      [[ $release_text =~ $sp_pattern ]] || die "无法确认系统与介质补丁版本 $sp 匹配" ;;
  esac
}

check_media_cpu() {
  local chip=$1 cpu_details model
  case "$cpu/$chip" in
    x86_64/x86|x86_64/x64|aarch64/arm64|aarch64/aarch64|loongarch64/loongarch64) ;;
    aarch64/hwarm*|aarch64/ftarm*|loongarch64/loongarch5000)
      cpu_details=$(LC_ALL=C lscpu)
      case $chip in
        hwarm) model='[Kk]unpeng|[Hh]i[Ss]ilicon' ;;
        hwarm920) model='[Kk]unpeng[^[:cntrl:]]*920' ;;
        ftarm2000) model='[Pp]hytium[^[:cntrl:]]*2000' ;;
        ftarm) model='[Pp]hytium|[Ff]eiteng' ;;
        loongarch5000) model='(3[AaCc]|3[Dd])5000' ;;
        *) die "无法核实专用介质的 CPU 型号：$chip" ;;
      esac
      [[ $cpu_details =~ $model ]] || die "CPU 型号与专用介质 $chip 不匹配或无法确认" ;;
    *) die "介质 CPU $chip 与主机 CPU $cpu 不匹配" ;;
  esac
}

check_media_platform() {
  local image_pattern target chip
  if [[ -n $url && $media_type == bin ]]; then
    printf '介质目标平台已按官方目录匹配。\n'
    return 0
  fi
  image=$(printf '%s' "${image##*/}" | tr '[:upper:]' '[:lower:]')
  image_pattern='^dm8_[0-9]{8}_[a-z0-9]+_[a-z0-9.]+(_sp[0-9]+)?_64[.](iso|zip)$'
  [[ $image =~ $image_pattern ]] || die "无法识别 DM8 64 位介质名称：$image"
  target=${image#dm8_*_}
  chip=${target%%_*}
  target=${target#*_}
  check_media_os "$target"
  check_media_cpu "$chip"
}

# ELF 启动程序直接核对位宽、端序和 e_machine。自解压 Shell 介质依赖原始镜像标识。
elf_bytes() {
  od -An -tx1 -j "$2" -N "$3" -- "$1" | tr -d '[:space:]'
}

check_binary() {
  [[ -x $media ]] || die "安装程序不可执行：$media"
  local magic offset width spec

  magic=$(elf_bytes "$media" 0 4)
  case $magic in
    7f454c46)
      for spec in '4 2' '18 2'; do
        offset=${spec% *}; width=${spec#* }
        [[ $(elf_bytes "$media" "$offset" "$width") == "$(elf_bytes "/proc/$$/exe" "$offset" "$width")" ]] ||
          die "DMInstall.bin 的 ELF 架构与本机 64 位用户空间不符"
      done ;;
    2321*) ;;
    *) die "安装介质不是可识别的 Linux ELF 或自解压脚本" ;;
  esac
}

check_iso() {
  [[ $(elf_bytes "$1" 32769 5) == 4344303031 ]] || die "未检测到 ISO 9660 文件系统：$1"
}

check_selected_media() {
  if [[ -z $url ]]; then
    if [[ $media_type == iso ]]; then
      check_iso "$media"
    else
      check_binary
    fi
  fi
  printf '平台与介质匹配：%s\n' "$image"
}

# --- src/install/directories.sh ---
resolve_directories() {
  local base_home

  # 查询已登记或将由 useradd 使用的主目录，无需创建账户。
  if getent passwd dmdba >/dev/null; then
    planned_home=$(getent passwd dmdba | cut -d: -f6)
  else
    base_home=$(PATH="$PATH:/usr/sbin:/sbin" useradd -D | sed -n 's/^HOME=//p')
    [[ $base_home == /* ]] || die "无法确定新用户主目录"
    planned_home=$base_home/dmdba
  fi
  DM_INSTALL_DIR=${DM_INSTALL_DIR:-$planned_home/dmdbms}
  DM_DATA_DIR=${DM_DATA_DIR:-$DM_INSTALL_DIR/data}
  DM_INSTALL_TMPDIR=${DM_INSTALL_TMPDIR:-/tmp}
  [[ -d $DM_INSTALL_TMPDIR ]] || die "安装临时目录不存在：$DM_INSTALL_TMPDIR"
  export DM_INSTALL_TMPDIR
}

make_parents() {
  local directory=$1

  [[ ! -d $directory ]] || return 0
  make_parents "$(dirname -- "$directory")"
  mkdir -- "$directory"
  # 新目录放在队首，回退时先移除子目录，再用 rmdir 清理空的父目录。
  parent_dirs=("$directory" ${parent_dirs[@]+"${parent_dirs[@]}"})
}

make_install_dir() {
  local directory=$1 identity

  make_parents "$(dirname -- "$directory")"
  mkdir -m 0750 -- "$directory"
  identity=$(object_identity "$directory")
  owned_dirs=("$identity $directory" ${owned_dirs[@]+"${owned_dirs[@]}"})
  chown dmdba:dinstall "$directory"
}

prepare_directories() {
  local target

  home=$(realpath -m -- "$DM_INSTALL_DIR")
  data=$(realpath -m -- "$DM_DATA_DIR")
  [[ $home != "$data" ]] || die "软件目录与数据目录须不同"
  for target in "$home" "$data" "$credentials"; do
    [[ ! -e $target && ! -L $target ]] || die "路径已存在，请核对已有安装：$target"
  done
  cd /
  runuser -u dmdba -- test -x "$media" || die "dmdba 无法执行安装介质，请检查挂载选项和目录权限"

  [[ $home != "$data/"* ]] || die "软件目录不能位于实例数据目录内"
  make_install_dir "$home"
  if [[ $data != "$home/"* ]]; then
    make_install_dir "$data"
  fi
}

# --- src/install/resources.sh ---
# --force 仅允许 CPU、可用内存和磁盘空间低于阈值；平台与介质仍须匹配。
resource_shortfall() {
  (( force )) || die "$1"
  report "警告：$1，已按 --force 继续。"
}

check_cpu_memory() {
  local min_cpu min_memory integer cores mem_kib

  min_cpu=${DM_MIN_CPU:-2}
  min_memory=${DM_MIN_AVAILABLE_MEMORY_MIB:-1024}
  integer='^[1-9][0-9]{0,7}$'
  [[ $min_cpu =~ $integer && $min_memory =~ $integer ]] || die "CPU 和内存预检阈值须为正整数（最多八位）"
  cores=$(nproc)
  mem_kib=$(awk '$1 == "MemAvailable:" && $3 == "kB" {print $2}' /proc/meminfo)
  [[ $cores =~ $digits && $mem_kib =~ $digits ]] || die "无法读取有效 CPU 数或 MemAvailable"
  printf 'CPU 可用 %s 个逻辑处理器，要求 %s；可用内存 %s MiB，要求 %s MiB。\n' "$cores" "$min_cpu" "$((mem_kib / 1024))" "$min_memory"
  (( cores >= min_cpu && mem_kib >= min_memory * 1024 )) || resource_shortfall "CPU 或可用内存不足"
}

disk_budget() {
  local dest=$1 required_mib=$2 probe dev free_kib

  [[ $dest == /* ]] || die "目录须为绝对路径：$dest"
  probe=$(realpath -m -- "$dest") || return 1
  while [[ ! -d $probe ]]; do probe=$(dirname -- "$probe"); done
  dev=$(stat -c %d -- "$probe") || return 1
  free_kib=$(LC_ALL=C df -k --output=avail -- "$probe" | awk 'END {print $1}') || return 1
  [[ $dev =~ $digits && $free_kib =~ $digits ]] || die "无法检查可用磁盘空间：$dest"
  printf '磁盘预算 %s MiB：%s（设备 %s）\n' "$required_mib" "$dest" "$dev" >&2
  printf '%s %s %s\n' "$dev" "$free_kib" "$required_mib"
}

check_space() {
  local software_budget data_budget temp_budget

  software_budget=$(disk_budget "$DM_INSTALL_DIR" 5120)
  data_budget=$(disk_budget "$DM_DATA_DIR" "$((2048 + 2 * ${LOG_SIZE:-4096}))")
  # ZIP 下载前先预留压缩包；拿到目录后按实际解压大小再校验。
  temp_budget=$(disk_budget "$DM_INSTALL_TMPDIR" "$((2048 + $1))")
  # 多个目录可能落在同一文件系统上，需要按设备合计用量，再与该设备的可用空间比较。
  if printf '%s\n' "$software_budget" "$data_budget" "$temp_budget" | awk '
    {dev=$1; need[dev]+=$3; if (!(dev in avail) || $2 < avail[dev]) avail[dev]=$2}
    END {for (d in need) {
      printf "设备 %s：可用 %.0f MiB，合计需要 %.0f MiB。\n", d, int(avail[d]/1024), need[d]
      if (avail[d] < need[d]*1024) failed=1
    } exit (failed ? 42 : 0)}
  '; then
    return 0
  else
    [[ $? == 42 ]] || die "无法汇总磁盘可用空间"
    resource_shortfall "磁盘可用空间不足"
  fi
}

# --- src/install/target.sh ---
incomplete_check() {
  if (( check_only && EUID != 0 )); then
    report "未检查：$1，请以 root 身份运行 --check 复核。"
  else
    die "无法检查：$1"
  fi
}

check_target_paths() {
  local target canonical ancestor
  for target in "$DM_INSTALL_DIR" "$DM_DATA_DIR"; do
    [[ $target == /* && $target != *$'\n'* && $target != *$'\r'* && $target != *'#'* ]] || die "安装路径须为不含换行或 # 的绝对路径：$target"
    canonical=$(realpath -m -- "$target") || die "无法解析路径：$target"
    ancestor=$target
    while [[ $ancestor != / && ! -e $ancestor && ! -L $ancestor ]]; do ancestor=$(dirname -- "$ancestor"); done
    [[ ! -L $target && ! -e $canonical ]] || die "路径已存在：$target"
    [[ -d $ancestor && -x $ancestor ]] || incomplete_check "目标路径 $target"
  done
  home=$(realpath -m -- "$DM_INSTALL_DIR")
  data=$(realpath -m -- "$DM_DATA_DIR")
  [[ $home != "$data" && $home != "$data/"* ]] || die "软件目录不能等于实例目录或位于实例目录内"
}

check_neighbor() {
  local saved=$1 target existing port
  local requested_home=$home requested_data=$data
  local instance db home data account_home
  [[ ! -L $saved && -f $saved/complete && ! -e $saved/removing ]] || die "安装记录不完整：$saved"
  verify_record_checksum "$saved" || die "安装记录校验失败：$saved"
  read_layout "$saved" || die "无法读取安装记录：$saved"
  [[ $INSTANCE_NAME != "$instance" ]] || die "实例名已存在：$instance"
  for target in "$requested_home" "$requested_data"; do
    for existing in "$home" "$data"; do
      [[ $target != "$existing" && $target != "$existing/"* && $existing != "$target/"* ]] ||
        die "目标目录与已有实例重叠：$target"
    done
  done
  port=$(awk -F= 'toupper($1) ~ /^[[:space:]]*PORT_NUM[[:space:]]*$/ {print $2+0; exit}' "$data/$db/dm.ini") || die "无法读取已有实例配置：$instance"
  [[ $port != "$PORT_NUM" ]] || die "TCP $PORT_NUM 已分配给 $instance"
}

resolve_install_record() {
  local saved
  record=$registry
  secondary=0
  credentials=/root/dm8-initial-passwords
  if [[ -d $registry && ! -L $registry && ! -x $registry ]]; then
    incomplete_check "安装记录 $registry"
  elif [[ -e $registry || -L $registry ]]; then
    [[ ! -L $registry && -f $registry/complete && ! -e $registry/removing ]] || die "已有安装记录不完整或正在卸载：$registry"
    secondary=1
    record=$registry/$INSTANCE_NAME.install
    credentials=$credentials-$INSTANCE_NAME
    if [[ -n ${ZSH_VERSION:-} ]]; then setopt localoptions nonomatch; fi
    for saved in "$registry" "$registry"/*.install; do
      [[ -e $saved || -L $saved ]] || continue
      check_neighbor "$saved"
    done
  fi
}

check_target_services() {
  local check_unit state
  unit="DmService${INSTANCE_NAME}.service"
  svc_config=/etc/dm_svc.conf
  for check_unit in "$unit" DmAPService.service; do
    if state=$(unit_state "$check_unit"); then
      if (( secondary )) && [[ $check_unit == DmAPService.service ]]; then
        [[ $state == loaded ]] || die "共享服务状态异常：$check_unit"
      elif [[ $check_unit != DmAPService.service || ! -d $registry || -x $registry ]]; then
        [[ $state == not-found ]] || die "服务已存在：$check_unit"
      fi
    else
      incomplete_check "服务 $check_unit"
    fi
  done
  if (( secondary )); then
    [[ -f $svc_config && ! -L $svc_config ]] || die "缺少共享达梦配置：$svc_config"
  elif [[ ! -d $registry || -x $registry ]]; then
    [[ ! -e $svc_config && ! -L $svc_config ]] || die "检测到已有达梦系统配置：$svc_config"
  fi
}

check_install_target() {
  local listeners
  check_target_paths
  resolve_install_record
  check_target_services
  if listeners=$(ss -H -ltn "sport = :$PORT_NUM"); then
    [[ -z $listeners ]] || die "TCP $PORT_NUM 已被占用"
  else
    incomplete_check "TCP $PORT_NUM 监听状态"
  fi
}

# --- src/install/rollback.sh ---
remove_unit() {
  local name=$1 state_after

  systemctl daemon-reload || return 1
  state_after=$(unit_state "$name") || return 1
  [[ $state_after != not-found ]] || return 0
  systemctl stop "$name" || return 1
  bash "$home/script/root/dm_service_uninstaller.sh" -n "${name%.service}" </dev/null || return 1
  systemctl daemon-reload || return 1
  [[ $(unit_state "$name") == not-found ]]
}

cleanup_temporary_files() {
  local failed=0

  if [[ -n $media_dir ]]; then
    if (( mount_attempted )) && mountpoint -q -- "$media_dir/iso"; then
      umount -- "$media_dir/iso" || {
        echo "卸载失败，保留挂载目录：$media_dir/iso" >&2
        failed=1
      }
    fi
    if (( ! failed )); then
      rm -rf --one-file-system -- "$media_dir" || failed=1
    fi
  fi
  if [[ -n $config ]]; then
    rm -f -- "$config" || failed=1
  fi
  return "$failed"
}

rollback_services() {
  local failed=0
  if (( registration_started )); then
    remove_unit "$unit" || {
      echo "无法注销服务：$unit" >&2
      failed=1
    }
  fi
  if (( root_started )); then
    remove_unit DmAPService.service || {
      echo "无法注销 DmAPService.service" >&2
      failed=1
    }
  fi
  return "$failed"
}

rollback_directories() {
  local entry directory
  for entry in "${owned_dirs[@]}"; do
    directory=${entry#* }
    # 删除前核对规范路径、设备号和 inode，防止误删安装期间被替换的目录。
    if [[ $(realpath -e -- "$directory") != "$directory" ||
          $(object_identity "$directory") != "${entry%% *}" ]]; then
      echo "目录标识已改变：$directory" >&2
      return 1
    fi
    rm -rf --one-file-system -- "$directory" || return 1
  done
  for directory in "${parent_dirs[@]}"; do
    rmdir -- "$directory" || return 1
  done
}

rollback_account() {
  if (( made_record )) && [[ -f $record/restore-profile ]]; then
    restore_login_profile "$record" "$planned_home" || return 1
  fi
  if (( added_auth_member )); then gpasswd -d dmdba dmdba || return 1; fi
  if (( made_auth_group )); then groupdel dmdba || return 1; fi
  if (( made_user )); then
    if [[ -n $new_user_home ]]; then
      userdel -r dmdba || return 1
    else
      userdel dmdba || return 1
    fi
  fi
  if (( made_group )); then groupdel dinstall || return 1; fi
}

# 退出处理已关闭 errexit。显式传递错误，任一步失败都保留后续资源供核查。
rollback_install() {
  local cleanup_failed=$1
  rollback_services || return 1
  (( ! cleanup_failed )) || return 1
  if (( root_started )); then rm -f -- "$svc_config" || return 1; fi
  rollback_directories || return 1
  rollback_account || return 1
  if (( made_credentials )); then rm -f -- "$credentials" || return 1; fi
  if (( made_record )); then rm -rf -- "$record" || return 1; fi
}

finish() {
  local rc=$1 failed=0

  trap - EXIT
  if [[ -n ${ZSH_VERSION:-} ]]; then
    trap - ZERR
  fi
  trap '' HUP INT TERM
  set +eu

  cleanup_temporary_files || failed=1
  if (( rc == 0 )); then
    if (( failed == 0 )); then
      report \
        '【安装完成】本实例仅供开发和联调，禁止用于生产环境。' \
        '本次部署为单机实例。主机发生故障时，业务连接会中断。' \
        '生产部署须按业务负载规划容量，配置访问控制和监控告警，并验证备份恢复及故障切换方案。'
    else
      report "临时资源清理失败，详情见 $install_log"
    fi
    exit "$failed"
  fi
  report "${stage}失败（退出码 ${rc}），正在回退。详情见 $install_log"
  rollback_install "$failed" || failed=1
  if (( failed )); then
    report "回退未完成，请查看 $install_log"
  else
    report "本次安装已回退。"
  fi
  exit "$rc"
}

begin_install() {
  dba=$(generate_password)
  auditor=$(generate_password)
  made_record=0
  made_auth_group=0
  added_auth_member=0
  made_group=0
  made_user=0
  new_user_home=''
  made_credentials=0
  config=''
  media_dir=''
  mount_attempted=0
  root_started=0
  registration_started=0
  owned_dirs=()
  parent_dirs=()
  rollback_armed=1

  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
}

on_exit() {
  local rc=$1

  if (( rollback_armed )); then
    finish "$rc"
  elif (( rc )) && [[ -n $install_log ]]; then
    report "预检失败（退出码 $rc），详情见 $install_log"
  fi
}

# --- src/install/download.sh ---
read_zip() {
  env -u UNZIP -u UNZIPOPT -u ZIPINFO -u ZIPINFOOPT LC_ALL=C unzip "$@"
}

select_zip_payload() {
  LC_ALL=C awk '
    $4 ~ /^[0-9]+$/ && $8 ~ /^[0-9]+\.[0-9]+$/ {
      name = $0
      for (i = 1; i <= 8; i++) sub(/^[[:space:]]*[^[:space:]]+/, "", name)
      sub(/^[[:space:]]+/, "", name)
      key = tolower(name)
      if (key ~ /[.]iso$/ || name ~ /(^|\/)DMInstall[.]bin$/) {
        count++
        member = name
        bytes = $4
        kind = key ~ /[.]iso$/ ? "iso" : "bin"
      }
      if (key ~ /_sha256[.]txt$/) {
        checksums[key] = name
        sizes[key] = $4
        duplicates[key]++
      }
    }
    END {
      if (count != 1) {
        print count ? "ZIP 中含有多个安装介质" : "ZIP 中缺少安装介质" > "/dev/stderr"
        exit 1
      }
      key = tolower(member) "_sha256.txt"
      if (duplicates[key] > 1 || sizes[key] > 8192) {
        print "异常的 SHA256 校验文件" > "/dev/stderr"
        exit 1
      }
      printf "%s\t%s\t%s\t%s\n", kind, bytes, member, checksums[key]
    }'
}

extract_zip_media() {
  local archive=$media_dir/package listing selection member checksum payload_bytes actual_digest

  listing=$(read_zip -Z -l -T "$archive")
  selection=$(printf '%s\n' "$listing" | select_zip_payload) || die "无法选定 ZIP 中的安装介质"
  IFS=$'\t' read -r media_type payload_bytes member checksum <<< "$selection"
  case $member$checksum in
    *[\*\?\[\\]*) die "ZIP 介质或校验文件包含 unzip 通配符" ;;
  esac
  (( ${#payload_bytes} <= 19 )) &&
    [[ ${#payload_bytes} != 19 || $payload_bytes < 4611686018427387905 ]] ||
    die "异常的介质长度"

  check_space "$(((payload_bytes + 1048575) / 1048576))"
  printf '正在解包并检查介质：%s\n' "$media_type" >&2
  media=$media_dir/payload
  # 只输出选中的条目，写入固定文件，避免使用 ZIP 条目决定落盘路径。
  (umask 077; read_zip -p "$archive" "$member" | head -c "$((payload_bytes + 1))" > "$media")
  [[ $(stat -c %s -- "$media") == "$payload_bytes" ]] || die "官方 ZIP 的介质大小不符"
  if [[ -n $checksum ]]; then
    (umask 077; read_zip -p "$archive" "$checksum" | head -c 8193 > "$media_dir/checksum")
    [[ $(stat -c %s -- "$media_dir/checksum") -le 8192 ]] || die "异常的 SHA256 校验文件"
    actual_digest=$(sha256sum < "$media")
    LC_ALL=C grep -Eiq "(^|[^[:alnum:]_])${actual_digest%% *}([^[:alnum:]_]|$)" "$media_dir/checksum" ||
      die "官方 ZIP 内的介质 SHA256 校验失败"
  fi
  if [[ $media_type == bin ]]; then
    chmod 0755 "$media"
  fi
}

prepare_media() {
  stage='准备安装临时目录'
  media_dir=$(mktemp -d -- "$DM_INSTALL_TMPDIR/dm8-media.XXXXXXXX")
  chmod 0711 "$media_dir"

  if [[ $media_type == zip ]]; then
    ensure_dependencies unzip:unzip
  fi

  if [[ -n $url ]]; then
    media=$media_dir/package
    stage='下载官方介质'
    report "正在下载达梦开发版（$(((download_bytes + 1048575) / 1048576)) MiB）……"
    fetch -o "$media" "$url"
    [[ $(stat -c %s -- "$media") == "$download_bytes" ]] || die "官方介质下载大小不符"
    if [[ $media_type == bin ]]; then
      chmod 0755 "$media"
    fi
  fi

  if [[ $media_type == zip ]]; then
    stage='解包与校验'
    extract_zip_media
  fi

  if [[ $media_type == iso ]]; then
    check_mount_dependencies
    stage='挂载 ISO 介质'
    check_iso "$media"
    mkdir "$media_dir/iso"
    mount_attempted=1
    mount -t iso9660 -o loop,ro,nodev,nosuid -- "$media" "$media_dir/iso"
    media=$media_dir/iso/DMInstall.bin
    [[ -f $media ]] || die "ISO 根目录缺少 DMInstall.bin"
  fi
  check_binary
}

# --- src/install/account.sh ---
prepare_account() {
  local user_home spool dmdba_home

  stage='准备账户和安装目录'
  if ! getent group dinstall >/dev/null; then
    groupadd dinstall
    made_group=1
  fi
  if ! id dmdba >/dev/null 2>&1; then
    user_home=$planned_home
    [[ ! -L $user_home ]] || die "新用户主目录是符号链接：$user_home"
    if [[ ! -e $user_home ]]; then
      for spool in /var/mail/dmdba /var/spool/mail/dmdba; do
        [[ ! -e $spool && ! -L $spool ]] || die "发现已有邮箱，请核对：$spool"
      done
      new_user_home=$user_home
    fi
    useradd -m -d "$user_home" -g dinstall -s /bin/bash dmdba
    made_user=1
  fi
  [[ $(id -gn dmdba) == dinstall && $(id -u dmdba) != 0 ]] || die "请核对 dmdba 账户和主组 dinstall"
  if [[ " $(id -Gn dmdba) " != *" dmdba "* ]]; then
    [[ ! -e $registry/auth-group ]] || die "共享认证组成员已发生变化，请核对 dmdba 账户"
    if ! getent group dmdba >/dev/null; then
      groupadd dmdba
      made_auth_group=1
    fi
    usermod -a -G dmdba dmdba
    added_auth_member=1
  fi
  dmdba_home=$(getent passwd dmdba | cut -d: -f6)
  [[ $dmdba_home == /* && -d $dmdba_home ]] || die "无法确定 dmdba 的主目录"
  [[ $dmdba_home == "$planned_home" ]] || die "账户主目录在预检后发生变化"
}

save_profile() {
  [[ -z $new_user_home ]] || return 0
  local profile=$planned_home/.bash_profile
  [[ ! -L $profile ]] || die "无法记录符号链接：$profile"
  if [[ -e $profile ]]; then
    [[ -f $profile && $(stat -c %h -- "$profile") == 1 ]] || die "无法记录账户配置：$profile"
    runuser -u dmdba -- tar -C "$planned_home" -cf - .bash_profile > "$record/profile.tar"
  fi
  : > "$record/restore-profile"
}

configure_login_environment() {
  local env_file
  if (( secondary )); then
    # 厂商安装器会修改共享账户的环境，附加实例安装后立即恢复。
    restore_login_profile "$record" "$planned_home"
    rm -- "$record/restore-profile"
  fi

  stage='配置 dmdba 登录环境'
  env_file=$home/dm8-env.sh
  # 用 Bash 转义写入登录脚本的路径。写操作由文件所属账户执行。
  env_command=$(bash -c 'printf "source %q" "$1"' bash "$env_file")
  {
    bash -c 'printf "export DM_HOME=%q\n" "$1"' bash "$home"
    cat <<'ENV'
case ${PATH:-}: in
  "$DM_HOME/bin:"*) ;;
  *) export PATH="$DM_HOME/bin${PATH:+:$PATH}" ;;
esac
case ${LD_LIBRARY_PATH:-}: in
  "$DM_HOME/bin:"*) ;;
  *) export LD_LIBRARY_PATH="$DM_HOME/bin${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ;;
esac
ENV
  } | runuser -u dmdba -- bash -c 'set -C; cat > "$1"' bash "$env_file"
  if (( ! secondary )); then
    printf '\n%s\n' "$env_command" | runuser -u dmdba -- bash -c 'cat >> "$1"' bash "$planned_home/.bash_profile"
  fi
}

# --- src/install/record.sh ---
# 记录目录由 root 创建。文件路径以 NUL 分隔，卸载器不执行记录中的内容。
begin_record() {
  local candidate parent
  mkdir -m 0700 -- "$record"
  made_record=1
  if (( secondary )); then return 0; fi
  for candidate in /tmp/hsperfdata_dmdba /var/mail/dmdba /var/spool/mail/dmdba; do
    parent=$(realpath -e -- "$(dirname -- "$candidate")") || continue
    candidate=$parent/${candidate##*/}
    if [[ ! -e $candidate && ! -L $candidate ]]; then
      printf '%s\0' "$candidate" >> "$record/absent"
    fi
  done
}

record_object() {
  local kind=$1 target=$2 identity
  [[ -e $target && ! -L $target ]] || return 1
  identity=$(object_identity "$target")
  printf '%s\0%s\0%s\0' "$kind" "$identity" "$target" >> "$record/objects"
}

record_install_objects() {
  local entry directory candidate
  for entry in "${owned_dirs[@]}"; do
    directory=${entry#* }
    [[ $(object_identity "$directory") == "${entry%% *}" ]] || die "目录已改变：$directory"
    record_object tree "$directory"
  done
  for directory in ${parent_dirs[@]+"${parent_dirs[@]}"}; do
    record_object empty "$directory"
  done
  if [[ -n $new_user_home ]]; then record_object tree "$new_user_home"; fi
  if [[ -f $record/absent ]]; then
    while IFS= read -r -d '' candidate; do
      [[ ! -L $candidate ]] || die "安装期间出现符号链接：$candidate"
      if [[ -d $candidate ]]; then
        record_object empty "$candidate"
      elif [[ -f $candidate ]]; then
        record_object file "$candidate"
      fi
    done < "$record/absent"
  fi
  record_object file "$credentials"
  record_object file "$install_log"
  if (( ! secondary )) && [[ -e $svc_config ]]; then record_object file "$svc_config"; fi
  if [[ -f $record/restore-profile ]]; then
    record_object account-home "$planned_home"
    if [[ -f $planned_home/.bash_profile ]]; then
      runuser -u dmdba -- sha256sum -- "$planned_home/.bash_profile" | cut -d' ' -f1 > "$record/profile.sha256"
    fi
  fi
}

complete_record() {
  printf '%s\0' "$INSTANCE_NAME" "$DB_NAME" "$home" "$data" "$planned_home" > "$record/layout"
  getent passwd dmdba > "$record/account"
  getent group dinstall | cut -d: -f3 > "$record/gid"
  if (( made_user )); then : > "$record/remove-user"; fi
  if (( made_group )); then : > "$record/remove-group"; fi
  record_install_objects
  (cd -- "$record" && sha256sum layout objects account gid > complete)
  if (( added_auth_member )); then
    # 共享账户归主安装记录管理，最后卸载主实例时才撤销成员关系。
    getent group dmdba | cut -d: -f3 > "$record/auth-group.pending"
    printf '%s\n' "$made_auth_group" >> "$record/auth-group.pending"
    mv -- "$record/auth-group.pending" "$registry/auth-group"
  fi
}

# --- src/install/database.sh ---
generate_password() {
  local random

  random=$(od -An -tx1 -N16 /dev/urandom | tr -d '[:space:]') || return 1
  [[ $random =~ ^[a-f0-9]{32}$ ]] || return 1
  printf 'Dm8_%s' "$random"
}

write_credentials() {
  (umask 077; set -C; : > "$credentials")
  made_credentials=1
  printf 'SYSDBA=%s\nSYSAUDITOR=%s\n' "$dba" "$auditor" > "$credentials"
}

xml_text() {
  printf '%s' "$1" | sed 's/\&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'
}

write_install_config() {
  config=$(mktemp /run/dm8-install.XXXXXXXX)
  cat > "$config" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<DATABASE>
  <LANGUAGE>en</LANGUAGE>
  <TIME_ZONE>+08:00</TIME_ZONE>
  <INSTALL_TYPE>0</INSTALL_TYPE>
  <INSTALL_PATH>$(xml_text "$home")</INSTALL_PATH>
  <INIT_DB>N</INIT_DB>
  <CREATE_DB_SERVICE>N</CREATE_DB_SERVICE>
  <STARTUP_DB_SERVICE>N</STARTUP_DB_SERVICE>
</DATABASE>
XML
  chown dmdba "$config"
}

install_software() {
  write_install_config
  stage='安装软件并初始化数据库'
  report "${stage}：$DB_NAME"
  local vendor_tmpdir=$media_dir/installer
  mkdir -m 0700 -- "$vendor_tmpdir"
  chown dmdba:dinstall "$vendor_tmpdir"
  runuser -u dmdba -- test -w "$vendor_tmpdir" &&
    runuser -u dmdba -- test -x "$vendor_tmpdir" ||
    die "dmdba 无法写入专用安装临时目录：$vendor_tmpdir，请检查 DM_INSTALL_TMPDIR 及其上级目录权限"
  runuser -u dmdba -- env DM_INSTALL_TMPDIR="$vendor_tmpdir" TMPDIR="$vendor_tmpdir" "$media" -q "$config"
}

initialize_database() {
  # 建库参数由 dminit 读取。部分介质会忽略安装 XML 中的 AUTO_ADJ_PARA。
  rm -f -- "$config"
  config=$(mktemp /run/dm8-install.XXXXXXXX)
  cat > "$config" <<CTL
DB_NAME=$DB_NAME
SYSTEM_PATH=$data
PAGE_SIZE=$PAGE_SIZE
EXTENT_SIZE=$EXTENT_SIZE
CHARSET=$CHARSET
CASE_SENSITIVE=$CASE_SENSITIVE
AUTO_ADJ_PARA=$AUTO_ADJ_PARA
${LOG_SIZE:+LOG_SIZE=$LOG_SIZE}
SYSDBA_PWD=$dba
SYSAUDITOR_PWD=$auditor
[$INSTANCE_NAME]
PORT_NUM=$PORT_NUM
CTL
  chown dmdba "$config"
  runuser -u dmdba -- env LD_LIBRARY_PATH="$home/bin" "$home/bin/dminit" "CONTROL=$config"
}

# --- src/install/services.sh ---
start_services() {
  stage='注册和启动服务'
  report "正在注册并启动 $unit"
  # 厂商脚本可能在注册服务后报错。提前记录执行阶段，回退时才能检查已创建的服务。
  if (( ! secondary )); then
    root_started=1
    bash "$home/script/root/root_installer.sh"
  fi
  ini=$data/$DB_NAME/dm.ini
  [[ -s $ini ]] || die "未生成实例配置：$ini"
  registration_started=1
  bash "$home/script/root/dm_service_installer.sh" -t dmserver -p "$INSTANCE_NAME" -dm_ini "$ini"
  systemctl daemon-reload
  systemctl enable --now "$unit"
}

wait_for_service() {
  local i

  for ((i=0; i<60; i++)); do
    if systemctl is-active --quiet "$unit" && bash -c 'exec 3<>"/dev/tcp/127.0.0.1/$1"' _ "$PORT_NUM" 2>/dev/null; then
      return 0
    fi
    sleep 1
  done
  systemctl status --no-pager "$unit" >&2 || true
  die "60 秒内未确认服务就绪，请检查 journalctl -u $unit 和 $home/log"
}

run_disql() {
  runuser -u dmdba -- env LD_LIBRARY_PATH="$home/bin" "$home/bin/disql" /nolog
}

enable_local_osauth() {
  stage='配置本机操作系统认证'
  report "正在为 $INSTANCE_NAME 启用本机 SYSDBA 认证并验证登录"
  run_disql >/dev/null <<SQL || die "写入本机认证参数失败"
WHENEVER SQLERROR EXIT 1
CONNECT SYSDBA/"$dba"@127.0.0.1:$PORT_NUM
SP_SET_PARA_VALUE(2, 'ENABLE_LOCAL_OSAUTH', 1);
EXIT
SQL
  systemctl restart "$unit"
  wait_for_service
}

verify_local_osauth() {
  local result
  stage='验证本机 SYSDBA 登录'
  result=$(run_disql <<SQL
WHENEVER SQLERROR EXIT 1
CONNECT /@localhost:$PORT_NUM AS SYSDBA
SELECT 'DM8_OS_' || 'AUTH_OK' FROM DUAL WHERE USER = 'SYSDBA';
EXIT
SQL
  ) || die "dmdba 使用操作系统身份连接实例失败"
  [[ $result == *DM8_OS_AUTH_OK* ]] || die "未能确认操作系统认证会话的数据库用户为 SYSDBA"
}

expire_passwords() {
  local account password

  stage='设置初始密码过期'
  for account in SYSAUDITOR SYSDBA; do
    password=$auditor
    [[ $account != SYSDBA ]] || password=$dba
    run_disql >/dev/null <<SQL || die "设置 $account 初始密码过期失败"
WHENEVER SQLERROR EXIT 1
CONNECT $account/"$password"@127.0.0.1:$PORT_NUM
ALTER USER "$account" PASSWORD EXPIRE;
EXIT
SQL
  done
}

# --- src/install/main.sh ---
preflight() {
  validate_settings "$@"
  read_os_release
  [[ -d /run/systemd/system ]] || die "需要正在运行的 systemd"
  command -v systemctl >/dev/null || die "找不到 systemctl，请检查当前系统的 systemd 安装"
  select_package_manager
  check_base_dependencies "$@"
  open_install_log
  detect_platform
  select_media "$@"
  check_media_platform
  check_selected_media

  resolve_directories
  check_cpu_memory
  check_space "$(((download_bytes + 1048575) / 1048576))"
  if (( check_only )); then
    case $media_type in
      zip) ensure_dependencies unzip:unzip ;;
      iso) check_mount_dependencies ;;
    esac
  fi
}

main() {
  parse_args "$@"
  shift "$option_count"

  (( check_only )) || (( EUID == 0 )) || die "请以 root 执行安装"
  PATH="$PATH:/usr/sbin:/sbin"
  open_install_log
  report '本脚本仅适用于开发环境，禁止用于生产环境。'
  # 两种模式共用预检；实际安装才会在预检通过后获取锁、创建账户和目录。
  preflight "$@"
  if (( ! check_only )); then
    report "已完成平台与资源预检：$os_id $version / $cpu"
    acquire_lock '另一个安装进程正在运行'
  fi
  check_install_target
  report_install_target
  if (( check_only )); then
    report '预检结束，本次未执行安装。'
    return 0
  fi
  execute_install
}

execute_install() {
  begin_install
  prepare_media

  begin_record
  prepare_account
  save_profile
  prepare_directories
  write_credentials

  install_software
  initialize_database
  configure_login_environment
  start_services
  wait_for_service
  enable_local_osauth
  expire_passwords
  verify_local_osauth
  report_instance
  complete_record
}

{
  trap 'on_exit $?' EXIT
  # Zsh 的 ERR_EXIT 在函数栈内失败时可能跳过顶层 EXIT。
  if [[ -n ${ZSH_VERSION:-} ]]; then
    TRAPZERR() {
      local rc=$?
      (( ZSH_SUBSHELL == 0 )) || return "$rc"
      trap - EXIT
      on_exit "$rc"
      return "$rc"
    }
  fi

  main "$@"
} </dev/null
