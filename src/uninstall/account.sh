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
  remove_auth_group=0
  if [[ -f $record/auth-group ]]; then
    local auth_gid saved_auth_gid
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
  fi
  if [[ -f $record/remove-group && -n $gid ]]; then
    [[ -z $(getent group dinstall | cut -d: -f4 | tr ',' '\n' | grep -vx dmdba) &&
       -z $(getent passwd | awk -F: -v gid="$gid" '$4==gid && $1!="dmdba" {print $1}') ]] ||
      die 'dinstall 组已有其他用户'
  fi
}
