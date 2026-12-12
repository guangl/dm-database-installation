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

main() {
  parse_args "$@"
  shift "$option_count"

  (( check_only )) || (( EUID == 0 )) || die "请以 root 执行安装"
  PATH="$PATH:/usr/sbin:/sbin"
  open_install_log
  report '本脚本仅适用于开发环境，禁止用于生产环境。'
  # 两种模式共用预检；实际安装才会在预检通过后获取锁、创建账户和目录。
  preflight "$@"
  if (( check_only )); then
    check_install_target
    report_install_target
    report '预检结束，本次未执行安装。'
    return 0
  fi
  report "已完成平台与资源预检：$os_id $version / $cpu"

  exec 9</run/lock
  flock -n 9 || die "另一个安装进程正在运行"
  check_install_target
  report_install_target
  begin_install
  prepare_media

  begin_record
  prepare_account
  save_profile
  prepare_directories
  write_credentials
  write_install_config

  install_database
  configure_login_environment
  start_services
  wait_for_service
  enable_local_osauth
  expire_passwords
  verify_local_osauth
  report_instance
  complete_record
}

on_exit() {
  local rc=$1

  if (( rollback_armed )); then
    finish "$rc"
  elif (( rc )) && [[ -n $install_log ]]; then
    report "预检失败（退出码 $rc），详情见 $install_log"
  fi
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
