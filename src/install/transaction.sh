generate_password() {
  local random

  random=$(od -An -tx1 -N16 /dev/urandom | tr -d '[:space:]') || return 1
  [[ $random =~ ^[a-f0-9]{32}$ ]] || return 1
  printf 'Dm8_%s' "$random"
}

restore_saved_profile() {
  if [[ -f $record/profile.absent ]]; then
    runuser -u dmdba -- rm -f -- "$planned_home/.bash_profile"
  else
    restore_profile_archive "$planned_home"
  fi
}

rollback_install() {
  local failed=$1 entry directory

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
  # 临时资源清理或服务注销失败时，保留后续文件和账户，供人工核查。
  if (( failed == 0 && root_started )); then
    rm -f -- "$svc_config" || failed=1
  fi
  if (( failed == 0 )); then
    for entry in "${owned_dirs[@]}"; do
      directory=${entry#* }
      # 删除前核对规范路径、设备号和 inode，防止误删安装期间被替换的目录。
      if [[ $(realpath -e -- "$directory") != "$directory" ||
            $(stat -c '%d:%i' -- "$directory") != "${entry%% *}" ]]; then
        echo "目录标识已改变：$directory" >&2
        failed=1
        break
      fi
      rm -rf --one-file-system -- "$directory" || {
        failed=1
        break
      }
    done
  fi
  if (( failed == 0 )); then
    for directory in "${parent_dirs[@]}"; do
      rmdir -- "$directory" || {
        failed=1
        break
      }
    done
  fi
  if (( failed == 0 && made_record )) && [[ -f $record/restore-profile ]]; then
    restore_saved_profile || failed=1
  fi
  if (( failed == 0 && added_auth_member )); then
    gpasswd -d dmdba dmdba || failed=1
  fi
  if (( failed == 0 && made_auth_group )); then
    groupdel dmdba || failed=1
  fi
  if (( failed == 0 && made_user )); then
    if [[ -n $new_user_home ]]; then
      userdel -r dmdba || failed=1
    else
      userdel dmdba || failed=1
    fi
  fi
  if (( failed == 0 && made_group )); then
    groupdel dinstall || failed=1
  fi
  if (( failed == 0 && made_credentials )); then
    rm -f -- "$credentials" || failed=1
  fi
  if (( failed == 0 && made_record )); then
    rm -rf -- "$record" || failed=1
  fi
  return "$failed"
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
