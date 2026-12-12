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
