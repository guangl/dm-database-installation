check_profile() {
  [[ -f $record/restore-profile && ! -f $record/profile-restored ]] || return 0
  local profile=$account_home/.bash_profile current=absent original=absent installed=absent
  profile_restored=0
  if (( has_profile_backup )); then
    original=$(runuser -u dmdba -- tar -xOf - .bash_profile < "$record/profile.tar" | sha256sum) ||
      die '无法读取账户配置备份'
    original=${original%% *}
  fi
  if [[ -e $profile || -L $profile ]]; then
    [[ -f $profile && ! -L $profile ]] || die "账户配置已改变：$profile"
    current=$(runuser -u dmdba -- sha256sum -- "$profile")
    current=${current%% *}
  fi
  if [[ -f $record/profile.sha256 ]]; then installed=$(cat "$record/profile.sha256"); fi
  # 只有已恢复到备份内容时才跳过重试，保留中断后用户写入的新配置。
  if [[ -f $record/restoring-profile && $current == "$original" ]]; then
    profile_restored=1
  else
    [[ $current == "$installed" ]] || die "账户配置已改变：$profile"
  fi
}

restore_profile() {
  [[ -f $record/restore-profile && ! -f $record/profile-restored ]] || return 0
  check_profile
  if (( ! profile_restored )); then
    : > "$record/restoring-profile"
    if (( has_profile_backup )); then
      restore_profile_archive "$account_home"
    else
      runuser -u dmdba -- rm -f -- "$account_home/.bash_profile"
    fi
  fi
  if [[ -f $record/version ]]; then
    : > "$record/profile-restored"
  else
    rm -- "$record/restore-profile"
  fi
}
