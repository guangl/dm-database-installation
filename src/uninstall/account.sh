# getent 返回 2 表示找不到指定条目，其他失败不能当作“已经删除”。
lookup_account() {
  getent "$1" "$2" || [[ $? == 2 ]]
}

check_group_members() {
  local name=$1 gid=$2 allowed=$3 others
  others=$(getent group "$name" | awk -F: '
    {n=split($4, members, ","); for (i=1; i<=n; i++) if (members[i] != "dmdba") print members[i]}')
  [[ -z $others ]] || die "$name 组已有其他用户"
  others=$(getent passwd | awk -F: -v gid="$gid" -v allowed="$allowed" '$4==gid && $1!=allowed {print $1}')
  [[ -z $others ]] || die "$name 组已有其他用户"
}

check_account() {
  local saved group_line auth_line saved_auth_gid removing_accounts=0
  if [[ -f $record/removing && ( -f $record/removing-files || ( ! -e $data && ! -L $data ) ) ]]; then
    removing_accounts=1
  fi
  saved=$(cat "$record/account")
  current_account=$(lookup_account passwd dmdba) || die '无法读取 dmdba 账户'
  if [[ -n $current_account ]]; then
    [[ $current_account == "$saved" ]] || die 'dmdba 账户已改变'
  else
    (( removing_accounts )) && [[ -f $record/remove-user ]] || die 'dmdba 账户缺失'
  fi

  group_line=$(lookup_account group dinstall) || die '无法读取 dinstall 组'
  install_gid=$(printf '%s\n' "$group_line" | cut -d: -f3)
  if [[ -n $install_gid ]]; then
    [[ $install_gid == "$(cat "$record/gid")" ]] || die 'dinstall 组已改变'
    if [[ -f $record/remove-group ]]; then check_group_members dinstall "$install_gid" dmdba; fi
  else
    (( removing_accounts )) && [[ -f $record/remove-group ]] || die 'dinstall 组缺失'
  fi

  remove_auth_group=0
  auth_gid=''
  [[ -f $record/auth-group ]] || return 0
  { IFS= read -r saved_auth_gid && IFS= read -r remove_auth_group; } < "$record/auth-group" || die '认证组记录不完整'
  [[ $saved_auth_gid =~ ^[0-9]+$ && $remove_auth_group == [01] ]] || die '认证组记录无效'
  auth_line=$(lookup_account group dmdba) || die '无法读取 dmdba 认证组'
  auth_gid=$(printf '%s\n' "$auth_line" | cut -d: -f3)
  if [[ -n $auth_gid ]]; then
    [[ $auth_gid == "$saved_auth_gid" ]] || die 'dmdba 认证组已改变'
    if (( remove_auth_group )); then check_group_members dmdba "$auth_gid" ''; fi
  else
    (( removing_accounts && remove_auth_group )) || die 'dmdba 认证组缺失'
  fi
}

remove_accounts() {
  local groups
  check_account
  if [[ -n $auth_gid && -n $current_account ]]; then
    groups=$(id -Gn dmdba)
    if [[ " $groups " == *" dmdba "* ]]; then gpasswd -d dmdba dmdba; fi
  fi
  if (( remove_auth_group )) && [[ -n $auth_gid ]]; then groupdel dmdba; fi
  if [[ -f $record/remove-user && -n $current_account ]]; then userdel dmdba; fi
  if [[ -f $record/remove-group && -n $install_gid ]]; then groupdel dinstall; fi
}
