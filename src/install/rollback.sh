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
