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
