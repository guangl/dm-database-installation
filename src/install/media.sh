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
