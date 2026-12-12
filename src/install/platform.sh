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
