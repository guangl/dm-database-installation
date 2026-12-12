main() {
  parse_args "$@"
  (( EUID == 0 )) || die '读取安装记录需要 root'
  exec 9</run/lock
  flock -n 9 || die '另一个安装或卸载进程正在运行'
  read_record
  check_instance
  check_account
  check_shared_services
  preview_services
  printf '\n【文件与账户处理】\n'
  process_objects check
  check_profile
  if [[ -f $record/auth-group ]]; then echo '  撤销安装时添加的认证组成员：dmdba'; fi
  if (( remove_auth_group )); then echo '  删除安装时创建的认证组：dmdba'; fi
  if [[ -f $record/remove-user ]]; then echo '  删除安装时创建的用户：dmdba'; fi
  if [[ -f $record/remove-group ]]; then echo '  删除安装时创建的组：dinstall'; fi
  if [[ -f $record/restore-profile ]]; then printf '  恢复安装前的配置：%s/.bash_profile\n' "$account_home"; fi
  if [[ $mode == --check ]]; then
    printf '\n【预检完成】本次仅预览。核对以上范围后，使用 --yes 永久删除本次安装的软件和数据库。\n'
    return
  fi
  : > "$record/removing"
  printf '\n【正在卸载】实例 %s，数据库 %s\n' "$instance" "$db"
  stop_services
  verify_record
  check_instance
  process_objects check > /dev/null
  check_profile
  remove_services
  echo '  正在清理安装文件并处理账户配置……'
  restore_profile
  : > "$record/removing-files"
  process_objects remove
  if [[ -f $record/auth-group ]] && getent passwd dmdba >/dev/null && [[ " $(id -Gn dmdba) " == *" dmdba "* ]]; then
    gpasswd -d dmdba dmdba
  fi
  if (( remove_auth_group )) && getent group dmdba >/dev/null; then groupdel dmdba; fi
  if [[ -f $record/remove-user ]] && getent passwd dmdba >/dev/null; then userdel dmdba; fi
  if [[ -f $record/remove-group ]] && getent group dinstall >/dev/null; then groupdel dinstall; fi
  rm -rf -- "$record"
  printf '\n【卸载完成】实例 %s（数据库 %s）的安装资源已清理。\n' "$instance" "$db"
}

{
  main "$@"
} </dev/null
