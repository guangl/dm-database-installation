preflight() {
  validate_settings "$@"
  read_os_release
  [[ -d /run/systemd/system ]] || die "需要正在运行的 systemd"
  command -v systemctl >/dev/null || die "找不到 systemctl，请检查当前系统的 systemd 安装"
  select_package_manager
  check_base_dependencies "$@"
  open_install_log
  detect_platform
  if (( $# == 0 )) && [[ $cpu == aarch64 || $cpu == loongarch64 ]]; then
    ensure_dependencies "${util_core_package}:lscpu"
  fi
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
