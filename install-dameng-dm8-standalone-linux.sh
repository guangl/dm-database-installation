#!/usr/bin/env bash
# 在使用 systemd 的全新 Linux 主机上部署一个 DM8 实例。
# 本脚本仅适用于开发环境，禁止用于生产环境。
# 整段解析完成后才执行，管道传输中断时不会开始安装。
{
set -euo pipefail
set +x
exec 3>&2
install_log=''
stage='预检'
report() {
  printf '%s\n' "$@" >&3
  if [[ -n $install_log ]]; then printf '%s\n' "$@" >> "$install_log"; fi
}
die() { report "$*"; exit 1; }
# 可直接修改默认值，或以 sudo env 传入同名变量。
DM_INSTALL_DIR=${DM_INSTALL_DIR:-}    # 留空使用 dmdba 主目录下的 dmdbms
DM_DATA_DIR=${DM_DATA_DIR:-}          # 留空使用软件目录下的 data
DB_NAME=${DB_NAME:-DAMENG}
INSTANCE_NAME=${INSTANCE_NAME:-DMSERVER}
PORT_NUM=${PORT_NUM:-5236}
CHARSET=${CHARSET:-1}                # 0 GB18030，1 UTF-8，2 EUC-KR
CASE_SENSITIVE=${CASE_SENSITIVE:-Y}  # Y 或 N
readonly PAGE_SIZE=32                # 固定 32 KB
readonly EXTENT_SIZE=32              # 固定每簇 32 页
LOG_SIZE=${LOG_SIZE:-}               # MB，留空采用安装介质默认值

check_only=0
force=0
while (( $# )); do
  case $1 in
    --check) check_only=1 ;;
    --force) force=1 ;;
    --) shift; break ;;
    -*) die "未知选项：$1（支持 --check 和 --force）" ;;
    *) break ;;
  esac
  shift
done
if (( ! check_only )) && (( EUID == 0 )) && [[ $(uname -s) == Linux ]]; then
  install_log=$(mktemp --suffix=.log "/var/log/dm8-install-$(date +%Y%m%d)-XXXXXXXX")
  printf '本次安装日志（含初始密码）：%s\n' "$install_log" >&2
  exec >> "$install_log" 2>&1
  trap 'rc=$?; if (( rc )); then report "预检失败（退出码 $rc），详情见 $install_log"; fi' EXIT
  printf '安装开始：%s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"
fi
report '本脚本仅适用于开发环境，禁止用于生产环境。'
[[ $# -le 1 ]] || die "用法：$0 [--check] [--force] [DMInstall.bin 或 ISO 路径]"
valid_name='^[A-Za-z][A-Za-z0-9_]{0,31}$'
valid_port='^[1-9][0-9]{0,4}$'
[[ $DB_NAME =~ $valid_name && $INSTANCE_NAME =~ $valid_name ]] || die "库名和实例名须以字母开头，只含字母、数字、下划线，最多 32 字符"
[[ $PORT_NUM =~ $valid_port ]] && (( PORT_NUM <= 65535 )) || die "端口应为 1–65535"
case $CHARSET in 0|1|2) ;; *) die "CHARSET 应为 0、1 或 2";; esac
case $CASE_SENSITIVE in Y|N) ;; *) die "CASE_SENSITIVE 应为 Y 或 N";; esac
log_element=''
if [[ -n $LOG_SIZE ]]; then
  valid_log='^[1-9][0-9]{2,3}$'
  [[ $LOG_SIZE =~ $valid_log ]] && (( LOG_SIZE >= 256 && LOG_SIZE <= 8192 )) || die "LOG_SIZE 应为 256–8192 MB"
  log_element="<LOG_SIZE>$LOG_SIZE</LOG_SIZE>"
fi
# 在创建锁、账户或目录前完成平台和介质检查。--check 也使用同一路径。
kernel=$(uname -s)
cpu=$(uname -m)
[[ $kernel == Linux ]] || die "当前平台 $kernel/${cpu}；此安装脚本仅支持 Linux。"
[[ -r /etc/os-release ]] || die "无法读取 /etc/os-release"
# 子 shell 隔离系统发行版变量，也避免读取调用者传入的 ID。
os_info=$(unset ID VERSION_ID VERSION PRETTY_NAME; . /etc/os-release
  printf '%s|%s|%s' "${ID:-}" "${VERSION_ID:-}" "${VERSION:-} ${PRETTY_NAME:-}")
os_id=${os_info%%|*}
release=${os_info#*|}
version=${release%%|*}
version=${version#V}
major=${version%%.*}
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
[[ -d /run/systemd/system ]] || die "需要正在运行的 systemd"
catalog=https://raw.githubusercontent.com/guangl/dm-database-installation/media-catalog/catalog.json
fetch() { curl --fail --silent --show-error --proto '=https' --connect-timeout 15 --retry 2 "$@"; }
resolve_download() {
  local product model_text os_label snapshot fallback_label=''
  case $cpu in
    x86_64) product=X86 ;;
    aarch64|loongarch64)
      model_text=$(LC_ALL=C lscpu)
      case $model_text in
        *[Kk]unpeng*920*) product=鲲鹏920 ;;
        *[Pp]hytium*2000*) product=飞腾2000 ;;
        *5000*) [[ $cpu == loongarch64 ]] || return 1; product=龙芯5000 ;;
        *) die "无法从 CPU 型号匹配官方开发版" ;;
      esac ;;
  esac
  case $os_id in
    debian)
      os_label=debian$version
      if [[ $cpu == x86_64 ]]; then os_label=rhel7; fallback_label=CentOS7; fi ;;
    arch) os_label=CentOS7; fallback_label=rhel7 ;;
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
      if [[ -n $service_pack ]]; then os_label="$os_label$service_pack"; fi ;;
    *) os_label="$os_id$version" ;;
  esac
  if ! snapshot=$(fetch --retry 0 --max-time 10 "$catalog"); then
    snapshot=$(fetch --max-time 15 -H 'Accept: application/vnd.github.raw+json' \
      'https://api.github.com/repos/guangl/dm-database-installation/contents/catalog.json?ref=media-catalog') || return 1
  fi
  printf '%s' "$snapshot" | jq -er --arg cpu "$product" --arg primary "$os_label" --arg fallback "$fallback_label" '
    def target:
      if has("os_release") then
        .os_release | if . then .id + .version_id + .service_pack else null end
      else .os | ascii_downcase | gsub("统信 | "; "") | gsub("麒麟"; "kylin") end;
    map(select(.version == "DM8" and (.cpu | ascii_downcase) == ($cpu | ascii_downcase))) as $rows
    | first(($primary, $fallback) | select(length > 0) | ascii_downcase as $label
            | [$rows[] | select(target == $label) | .url] | select(length > 0)) // []
    | if length != 1 then error("官方目录中没有唯一匹配项：\($cpu) / \($primary)") else .[0] end
    | if test("\\Ahttps://download[.]dameng[.]com/eco/adapter/DM8/[A-Za-z0-9._/-]+\\z")
         and (contains("..") | not) then . else error("目录中含不可识别的下载地址") end
  '
}

media=''
url=''
download_bytes=0
media_type=bin
image=''
if (( $# == 0 )); then
  command -v jq >/dev/null || die "在线选包需要 jq"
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
else
  media=$(realpath -- "$1") || die "找不到安装介质：$1"
  [[ -f $media && -r $media ]] || die "无法读取安装介质：$media"
  case $media in
    *.[iI][sS][oO]) media_type=iso; image=${media##*/} ;;
    *)
      source_device=$(findmnt -n -o SOURCE -T "$media") || die "无法识别安装介质所在的挂载点"
      if [[ $source_device == /dev/loop* && -r /sys/class/block/${source_device##*/}/loop/backing_file ]]; then
        IFS= read -r image < "/sys/class/block/${source_device##*/}/loop/backing_file"
      fi ;;
  esac
  if [[ -z $image || $image != [dD][mM]8_* ]]; then image=${DM_MEDIA_NAME:-}; fi
  [[ -n $image ]] || die "无法推断介质目标平台；请用 DM_MEDIA_NAME 指定原始 DM8 ISO 或 ZIP 文件名。"
fi
if [[ -n $url && $media_type == bin ]]; then
  printf '介质目标平台已按官方目录匹配。\n'
else
  image=$(printf '%s' "${image##*/}" | tr '[:upper:]' '[:lower:]')
  image_pattern='^dm8_[0-9]{8}_[a-z0-9]+_[a-z0-9.]+(_sp[0-9]+)?_64[.](iso|zip)$'
  [[ $image =~ $image_pattern ]] || die "无法识别 DM8 64 位介质名称：$image"
  target=${image#dm8_*_}
  chip=${target%%_*}
  target=${target#*_}
  os_tag=${target%%_*}
  case "$os_id/$os_tag" in
    debian/rh6|debian/rh7|debian/centos7|arch/rh7|arch/centos7)
      if [[ $cpu == x86_64 ]]; then
        platform=$os_tag
        printf '%s x86_64 使用兼容介质：%s\n' "$os_id" "$os_tag"
      fi ;;
    centos/centos"$major"|ubuntu/ubuntu"$major") platform=$os_tag ;;
  esac
  [[ $os_tag == "$platform" ]] || die "介质系统 $os_tag 与当前系统 $platform 不匹配"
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
fi
# ELF 启动程序直接核对位宽、端序和 e_machine。自解压 Shell 介质依赖原始镜像标识。
elf_bytes() { od -An -tx1 -j "$2" -N "$3" -- "$1" | tr -d '[:space:]'; }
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
if [[ -z $url ]]; then
  if [[ $media_type == iso ]]; then check_iso "$media"; else check_binary; fi
fi
printf '平台与介质匹配：%s\n' "$image"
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

min_cpu=${DM_MIN_CPU:-2}
min_memory=${DM_MIN_AVAILABLE_MEMORY_MIB:-1024}
integer='^[1-9][0-9]{0,7}$'
[[ $min_cpu =~ $integer && $min_memory =~ $integer ]] || die "CPU 和内存预检阈值须为正整数（最多八位）"
cores=$(nproc)
mem_kib=$(awk '$1 == "MemAvailable:" && $3 == "kB" {print $2}' /proc/meminfo)
digits='^[0-9]+$'
[[ $cores =~ $digits && $mem_kib =~ $digits ]] || die "无法读取有效 CPU 数或 MemAvailable"
printf 'CPU 可用 %s 个逻辑处理器，要求 %s；可用内存 %s MiB，要求 %s MiB。\n' "$cores" "$min_cpu" "$((mem_kib / 1024))" "$min_memory"
resource_shortfall() {
  (( force )) || die "$1"
  report "警告：$1，已按 --force 继续。"
}
(( cores >= min_cpu && mem_kib >= min_memory * 1024 )) || resource_shortfall "CPU 或可用内存不足"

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
check_space "$(((download_bytes + 1048575) / 1048576))"
if [[ $media_type == zip ]]; then
  perl -MArchive::Zip -MDigest::SHA -MCompress::Zlib -e 1 || die "在线 ZIP 安装需要 Perl 和 Archive::Zip 模块"
fi
if (( check_only )); then exit 0; fi
(( EUID == 0 )) || die "请以 root 执行安装"
report "已完成平台与资源预检：$os_id $version / $cpu"
xml_text() { printf '%s' "$1" | sed 's/\&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'; }
unit="DmService${INSTANCE_NAME}.service"
exec 9>/run/lock/install-dm8.lock
flock -n 9 || die "另一个安装进程正在运行"
credentials=/root/dm8-initial-passwords
unit_state() {
  local value
  value=$(systemctl show -p LoadState "$1") || [[ $value == LoadState=not-found ]] || return 1
  [[ $value == LoadState=?* ]] || return 1
  printf '%s' "${value#LoadState=}"
}
for check_unit in "$unit" DmAPService.service; do
  [[ $(unit_state "$check_unit") == not-found ]] || die "服务已存在或无法检查：$check_unit"
done
svc_config=/etc/dm_svc.conf
[[ ! -e $svc_config && ! -L $svc_config ]] || die "检测到已有达梦系统配置：$svc_config"
listeners=$(ss -H -ltn "sport = :$PORT_NUM")
[[ -z $listeners ]] || die "TCP $PORT_NUM 已被占用"
generate_password() {
  local random
  random=$(openssl rand -hex 16) || return 1
  [[ $random =~ ^[a-f0-9]{32}$ ]] || return 1
  printf 'Dm8_%s' "$random"
}
dba=$(generate_password)
auditor=$(generate_password)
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

finish() {
  local rc=$1 failed=0 entry directory
  trap - EXIT
  if [[ -n ${ZSH_VERSION:-} ]]; then trap - ZERR; fi
  trap '' HUP INT TERM
  set +eu
  if [[ -n $media_dir ]]; then
    if (( mount_attempted )) && mountpoint -q -- "$media_dir/iso"; then
      umount -- "$media_dir/iso" || { echo "卸载失败，保留挂载目录：$media_dir/iso" >&2; failed=1; }
    fi
    if (( ! failed )); then rm -rf --one-file-system -- "$media_dir" || failed=1; fi
  fi
  if [[ -n $config ]]; then rm -f -- "$config" || failed=1; fi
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
  if (( registration_started )); then remove_unit "$unit" || { echo "无法注销服务：$unit" >&2; failed=1; }; fi
  if (( root_started )); then remove_unit DmAPService.service || { echo "无法注销 DmAPService.service" >&2; failed=1; }; fi
  if (( failed == 0 && root_started )); then rm -f -- "$svc_config" || failed=1; fi
  if (( failed == 0 )); then
    for entry in "${owned_dirs[@]}"; do
      directory=${entry#* }
      if [[ $(realpath -e -- "$directory") != "$directory" ||
            $(stat -c '%d:%i' -- "$directory") != "${entry%% *}" ]]; then
        echo "目录标识已改变：$directory" >&2
        failed=1
        break
      fi
      rm -rf --one-file-system -- "$directory" || { failed=1; break; }
    done
  fi
  if (( failed == 0 )); then
    for directory in "${parent_dirs[@]}"; do
      rmdir -- "$directory" || { failed=1; break; }
    done
  fi
  if (( failed == 0 && made_user )); then
    if [[ -n $new_user_home ]]; then
      userdel -r dmdba || failed=1
    else
      userdel dmdba || failed=1
    fi
  fi
  if (( failed == 0 && made_group )); then groupdel dinstall || failed=1; fi
  if (( failed == 0 && made_credentials )); then rm -f -- "$credentials" || failed=1; fi
  if (( failed )); then
    report "回退未完成，请查看 $install_log"
  else
    report "本次安装已回退。"
  fi
  exit "$rc"
}
# Zsh 的 ERR_EXIT 在函数栈内失败时可直接退出而跳过顶层 EXIT。
if [[ -n ${ZSH_VERSION:-} ]]; then
  TRAPZERR() {
    local rc=$?
    (( ZSH_SUBSHELL == 0 )) || return "$rc"
    finish "$rc"
  }
fi
trap 'finish $?' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ -n $url || $media_type == iso ]]; then
  media_dir=$(mktemp -d -- "$DM_INSTALL_TMPDIR/dm8-media.XXXXXXXX")
  chmod 0711 "$media_dir"
fi
if [[ -n $url ]]; then
  media=$media_dir/package
  stage='下载官方介质'
  report "正在下载达梦开发版（$(((download_bytes + 1048575) / 1048576)) MiB）……"
  fetch -o "$media" "$url"
  [[ $(stat -c %s -- "$media") == "$download_bytes" ]] || die "官方介质下载大小不符"
  if [[ $media_type == bin ]]; then chmod 0755 "$media"; fi
fi
if [[ $media_type == zip ]]; then
  # 只读取唯一的安装载荷，固定输出路径，不展开归档中的路径。
  zip_payload() {
    perl -MArchive::Zip=:ERROR_CODES,:CONSTANTS -MDigest::SHA -MCompress::Zlib=crc32 \
      - "$media_dir" "$1" <<'PERL'
use strict;
use warnings;
my ($dir, $action) = @ARGV;
my $zip = Archive::Zip->new;
$zip->read("$dir/package") == AZ_OK or die "无法读取官方 ZIP\n";
my @payloads = grep { $_->fileName =~ /[.]iso\z/i || $_->fileName =~ m{(?:^|/)DMInstall[.]bin\z} } $zip->members;
@payloads == 1 or die "官方 ZIP 中找不到唯一的 ISO 或 DMInstall.bin\n";
my ($member) = @payloads;
if ($action eq 'inspect') {
    print(($member->fileName =~ /[.]iso\z/i ? 'iso' : 'bin'), ' ', $member->uncompressedSize, "\n");
    exit;
}

# 按块处理成员，并核对实际长度和 CRC。输出位置始终由安装脚本指定。
sub read_member {
    my ($entry, $consume) = @_;
    my ($size, $crc) = (0, 0);
    my ($expected_size, $expected_crc) = ($entry->uncompressedSize, $entry->crc32);
    $entry->desiredCompressionMethod(COMPRESSION_STORED);
    $entry->rewindData == AZ_OK or die "无法打开 ZIP 成员\n";
    while (1) {
        my ($chunk, $status) = $entry->readChunk;
        $status == AZ_OK || $status == AZ_STREAM_END or die "ZIP 解压失败\n";
        $size += length $$chunk;
        $size <= $expected_size or die "ZIP 成员超过声明长度\n";
        $crc = crc32($$chunk, $crc);
        $consume->($chunk);
        last if $status == AZ_STREAM_END;
    }
    $size == $expected_size && $crc == $expected_crc or die "ZIP 成员校验失败\n";
}

my $sum_name = lc($member->fileName . '_sha256.txt');
my @sums = grep { lc($_->fileName) eq $sum_name } $zip->members;
my $checksums = '';
if (@sums) {
    @sums == 1 && $sums[0]->uncompressedSize <= 8192 or die "异常的 SHA256 校验文件\n";
    read_member($sums[0], sub { $checksums .= ${$_[0]} });
}
my $digest = Digest::SHA->new(256);
open my $out, '>:raw', "$dir/payload" or die $!;
read_member($member, sub {
    my ($chunk) = @_;
    print {$out} $$chunk or die $!;
    $digest->add($$chunk) if @sums;
});
close $out or die $!;
if (@sums) {
    my $hash = $digest->hexdigest;
    $checksums =~ /\b\Q$hash\E\b/i or die "官方 ZIP 内的介质 SHA256 校验失败\n";
}
PERL
  }
  stage='解包与校验'
  payload=$(zip_payload inspect)
  media_type=${payload%% *}
  payload_bytes=${payload#* }
  check_space "$(((payload_bytes + 1048575) / 1048576))"
  printf '正在解包并检查介质：%s\n' "$media_type" >&2
  zip_payload extract
  media=$media_dir/payload
  if [[ $media_type == bin ]]; then chmod 0755 "$media"; fi
fi
if [[ $media_type == iso ]]; then
  check_iso "$media"
  mkdir "$media_dir/iso"
  mount_attempted=1
  mount -t iso9660 -o loop,ro,nodev,nosuid -- "$media" "$media_dir/iso"
  media=$media_dir/iso/DMInstall.bin
  [[ -f $media ]] || die "ISO 根目录缺少 DMInstall.bin"
fi
check_binary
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
dmdba_home=$(getent passwd dmdba | cut -d: -f6)
[[ $dmdba_home == /* && -d $dmdba_home ]] || die "无法确定 dmdba 的主目录"
[[ $dmdba_home == "$planned_home" ]] || die "账户主目录在预检后发生变化"
home=$(realpath -m -- "$DM_INSTALL_DIR")
data=$(realpath -m -- "$DM_DATA_DIR")
[[ $home != "$data" ]] || die "软件目录与数据目录须不同"
for target in "$home" "$data" "$credentials"; do
  [[ ! -e $target && ! -L $target ]] || die "路径已存在，请核对已有安装：$target"
done
cd /
runuser -u dmdba -- test -x "$media" || die "dmdba 无法执行安装介质，请检查挂载选项和目录权限"
make_parents() {
  local directory=$1
  [[ ! -d $directory ]] || return 0
  make_parents "$(dirname -- "$directory")"
  mkdir -- "$directory"
  parent_dirs=("$directory" ${parent_dirs[@]+"${parent_dirs[@]}"})
}
make_install_dir() {
  local directory=$1 identity
  make_parents "$(dirname -- "$directory")"
  mkdir -m 0750 -- "$directory"
  identity=$(stat -c '%d:%i' -- "$directory")
  owned_dirs=("$identity $directory" ${owned_dirs[@]+"${owned_dirs[@]}"})
  chown dmdba:dinstall "$directory"
}
[[ $home != "$data/"* ]] || die "软件目录不能位于实例数据目录内"
make_install_dir "$home"
if [[ $data != "$home/"* ]]; then make_install_dir "$data"; fi
(umask 077; set -C; : > "$credentials")
made_credentials=1
printf 'SYSDBA=%s\nSYSAUDITOR=%s\n' "$dba" "$auditor" > "$credentials"
config=$(mktemp /run/dm8-install.XXXXXXXX)
cat > "$config" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<DATABASE>
  <LANGUAGE>en</LANGUAGE>
  <TIME_ZONE>+08:00</TIME_ZONE>
  <INSTALL_TYPE>0</INSTALL_TYPE>
  <INSTALL_PATH>$(xml_text "$home")</INSTALL_PATH>
  <INIT_DB>Y</INIT_DB>
  <DB_PARAMS>
    <PATH>$(xml_text "$data")</PATH>
    <DB_NAME>$DB_NAME</DB_NAME>
    <INSTANCE_NAME>$INSTANCE_NAME</INSTANCE_NAME>
    <PORT_NUM>$PORT_NUM</PORT_NUM>
    <CHARSET>$CHARSET</CHARSET>
    <CASE_SENSITIVE>$CASE_SENSITIVE</CASE_SENSITIVE>
    <PAGE_SIZE>$PAGE_SIZE</PAGE_SIZE>
    <EXTENT_SIZE>$EXTENT_SIZE</EXTENT_SIZE>
    $log_element
    <SYSDBA_PWD>$dba</SYSDBA_PWD>
    <SYSAUDITOR_PWD>$auditor</SYSAUDITOR_PWD>
  </DB_PARAMS>
  <CREATE_DB_SERVICE>N</CREATE_DB_SERVICE>
  <STARTUP_DB_SERVICE>N</STARTUP_DB_SERVICE>
</DATABASE>
XML
chown dmdba "$config"
stage='安装软件并初始化数据库'
report "${stage}：$DB_NAME"
runuser -u dmdba -- "$media" -q "$config"
stage='注册和启动服务'
report "正在注册并启动 $unit"
root_started=1
bash "$home/script/root/root_installer.sh"
ini=$data/$DB_NAME/dm.ini
[[ -s $ini ]] || die "未生成实例配置：$ini"
registration_started=1
bash "$home/script/root/dm_service_installer.sh" -t dmserver -p "$INSTANCE_NAME" -dm_ini "$ini"
systemctl daemon-reload
systemctl enable --now "$unit"
for ((i=0; i<60; i++)); do
  if systemctl is-active --quiet "$unit" && bash -c 'exec 3<>"/dev/tcp/127.0.0.1/$1"' _ "$PORT_NUM" 2>/dev/null; then
    stage='设置初始密码过期'
    for account in SYSAUDITOR SYSDBA; do
      password=$auditor
      [[ $account != SYSDBA ]] || password=$dba
      runuser -u dmdba -- env LD_LIBRARY_PATH="$home/bin" "$home/bin/disql" /nolog >/dev/null <<SQL || die "设置 $account 初始密码过期失败"
WHENEVER SQLERROR EXIT 1
CONNECT $account/"$password"@127.0.0.1:$PORT_NUM
ALTER USER "$account" PASSWORD EXPIRE;
EXIT
SQL
    done
    # 凭据只追加到本次安装的私有日志。
    printf '\n[本次安装生成的初始密码（明文）]\nSYSDBA=%s\nSYSAUDITOR=%s\n' "$dba" "$auditor" >> "$install_log"
    echo "安装日志：$install_log"
    echo "初始密码保存在 ${credentials}，首次登录请改密。"
    report "服务已启动，127.0.0.1:$PORT_NUM 可连接。配置文件：$ini"
    exit 0
  fi
  sleep 1
done
systemctl status --no-pager "$unit" >&2 || true
die "60 秒内未确认服务就绪，请检查 journalctl -u $unit 和 $home/log"
} </dev/null
