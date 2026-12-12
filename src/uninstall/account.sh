check_auth_group() {
  local auth_gid saved_auth_gid
  remove_auth_group=0
  [[ -f $record/auth-group ]] || return 0

  { IFS= read -r saved_auth_gid && IFS= read -r remove_auth_group; } < "$record/auth-group" || die '认证组记录不完整'
  [[ $saved_auth_gid =~ ^[0-9]+$ && $remove_auth_group == [01] ]] || die '认证组记录无效'
  auth_gid=$(getent group dmdba | cut -d: -f3) || auth_gid=''
  if [[ -n $auth_gid || ! -f $record/removing ]]; then
    [[ -n $auth_gid && $auth_gid == "$saved_auth_gid" ]] || die 'dmdba 认证组已改变'
  fi
  if (( remove_auth_group )) && [[ -n $auth_gid ]]; then
    [[ -z $(getent group dmdba | cut -d: -f4 | tr ',' '\n' | grep -vx dmdba) &&
       -z $(getent passwd | awk -F: -v gid="$auth_gid" '$4==gid {print $1}') ]] || die 'dmdba 认证组已有其他用户'
  fi
}

check_account() {
  local current saved gid
  saved=$(cat "$record/account")
  current=$(getent passwd dmdba) || current=''
  if [[ -n $current || ! -f $record/removing ]]; then
    [[ -n $current && $current == "$saved" ]] || die 'dmdba 账户已改变'
  fi
  gid=$(getent group dinstall | cut -d: -f3) || gid=''
  if [[ -n $gid || ! -f $record/removing ]]; then
    [[ -n $gid && $gid == "$(cat "$record/gid")" ]] || die 'dinstall 组已改变'
  fi
  check_auth_group
  if [[ -f $record/remove-group && -n $gid ]]; then
    [[ -z $(getent group dinstall | cut -d: -f4 | tr ',' '\n' | grep -vx dmdba) &&
       -z $(getent passwd | awk -F: -v gid="$gid" '$4==gid && $1!="dmdba" {print $1}') ]] ||
      die 'dinstall 组已有其他用户'
  fi
}

check_profile() {
  [[ -f $record/restore-profile ]] || return 0
  [[ ! -e $record/restoring-profile ]] || return 0
  local profile=$account_home/.bash_profile hash
  if [[ -f $record/profile.sha256 ]]; then
    [[ -f $profile && ! -L $profile ]] || die "账户配置已改变：$profile"
    hash=$(runuser -u dmdba -- sha256sum -- "$profile")
    [[ ${hash%% *} == "$(cat "$record/profile.sha256")" ]] || die "账户配置已改变：$profile"
  else
    [[ ! -e $profile && ! -L $profile ]] || die "账户配置已改变：$profile"
  fi
}

restore_profile() {
  [[ -f $record/restore-profile ]] || return 0
  : > "$record/restoring-profile"
  restore_login_profile "$record" "$account_home"
  rm -- "$record/restore-profile"
}

preview_account() {
  if [[ -f $record/auth-group ]]; then echo '  撤销安装时添加的认证组成员：dmdba'; fi
  if (( remove_auth_group )); then echo '  删除安装时创建的认证组：dmdba'; fi
  if [[ -f $record/remove-user ]]; then echo '  删除安装时创建的用户：dmdba'; fi
  if [[ -f $record/remove-group ]]; then echo '  删除安装时创建的组：dinstall'; fi
  if [[ -f $record/restore-profile ]]; then printf '  恢复安装前的配置：%s/.bash_profile\n' "$account_home"; fi
}

remove_account() {
  if [[ -f $record/auth-group ]] && getent passwd dmdba >/dev/null && [[ " $(id -Gn dmdba) " == *" dmdba "* ]]; then
    gpasswd -d dmdba dmdba
  fi
  if (( remove_auth_group )) && getent group dmdba >/dev/null; then groupdel dmdba; fi
  if [[ -f $record/remove-user ]] && getent passwd dmdba >/dev/null; then userdel dmdba; fi
  if [[ -f $record/remove-group ]] && getent group dinstall >/dev/null; then groupdel dinstall; fi
}
