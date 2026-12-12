prepare_account() {
  local user_home spool dmdba_home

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
  if [[ " $(id -Gn dmdba) " != *" dmdba "* ]]; then
    [[ ! -e $registry/auth-group ]] || die "共享认证组成员已发生变化，请核对 dmdba 账户"
    if ! getent group dmdba >/dev/null; then
      groupadd dmdba
      made_auth_group=1
    fi
    usermod -a -G dmdba dmdba
    added_auth_member=1
  fi
  dmdba_home=$(getent passwd dmdba | cut -d: -f6)
  [[ $dmdba_home == /* && -d $dmdba_home ]] || die "无法确定 dmdba 的主目录"
  [[ $dmdba_home == "$planned_home" ]] || die "账户主目录在预检后发生变化"
}

save_profile() {
  [[ -z $new_user_home ]] || return 0
  local profile=$planned_home/.bash_profile
  [[ ! -L $profile ]] || die "无法记录符号链接：$profile"
  if [[ -e $profile ]]; then
    [[ -f $profile && $(stat -c %h -- "$profile") == 1 ]] || die "无法记录账户配置：$profile"
    runuser -u dmdba -- tar -C "$planned_home" -cf - .bash_profile > "$record/profile.tar"
  fi
  : > "$record/restore-profile"
}

configure_login_environment() {
  local env_file
  if (( secondary )); then
    # 厂商安装器会修改共享账户的环境，附加实例安装后立即恢复。
    restore_login_profile "$record" "$planned_home"
    rm -- "$record/restore-profile"
  fi

  stage='配置 dmdba 登录环境'
  env_file=$home/dm8-env.sh
  # 用 Bash 转义写入登录脚本的路径。写操作由文件所属账户执行。
  env_command=$(bash -c 'printf "source %q" "$1"' bash "$env_file")
  {
    bash -c 'printf "export DM_HOME=%q\n" "$1"' bash "$home"
    cat <<'ENV'
case ${PATH:-}: in
  "$DM_HOME/bin:"*) ;;
  *) export PATH="$DM_HOME/bin${PATH:+:$PATH}" ;;
esac
case ${LD_LIBRARY_PATH:-}: in
  "$DM_HOME/bin:"*) ;;
  *) export LD_LIBRARY_PATH="$DM_HOME/bin${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ;;
esac
ENV
  } | runuser -u dmdba -- bash -c 'set -C; cat > "$1"' bash "$env_file"
  if (( ! secondary )); then
    printf '\n%s\n' "$env_command" | runuser -u dmdba -- bash -c 'cat >> "$1"' bash "$planned_home/.bash_profile"
  fi
}
