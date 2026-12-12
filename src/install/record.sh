# 记录目录由 root 创建。文件路径以 NUL 分隔，卸载器不执行记录中的内容。
begin_record() {
  local candidate parent
  mkdir -m 0700 -- "$record"
  made_record=1
  if (( secondary )); then return 0; fi
  for candidate in /tmp/hsperfdata_dmdba /var/mail/dmdba /var/spool/mail/dmdba; do
    parent=$(realpath -e -- "$(dirname -- "$candidate")") || continue
    candidate=$parent/${candidate##*/}
    if [[ ! -e $candidate && ! -L $candidate ]]; then
      printf '%s\0' "$candidate" >> "$record/absent"
    fi
  done
}

save_profile() {
  local profile=$planned_home/.bash_profile
  [[ ! -L $profile ]] || die "无法记录符号链接：$profile"
  if [[ -e $profile ]]; then
    [[ -f $profile && $(stat -c %h -- "$profile") == 1 ]] || die "无法记录账户配置：$profile"
    runuser -u dmdba -- tar -C "$planned_home" -cf - .bash_profile > "$record/profile.tar"
  else
    : > "$record/profile.absent"
  fi
  : > "$record/restore-profile"
}

record_object() {
  local kind=$1 target=$2 identity
  [[ -e $target && ! -L $target ]] || return 1
  identity=$(object_identity "$target")
  [[ -z ${3:-} || $identity == "$3" ]] || die "对象已改变：$target"
  printf '%s\0%s\0%s\0' "$kind" "$identity" "$target" >> "$record/objects"
}

complete_record() {
  local entry candidate
  printf '%s\0' "$INSTANCE_NAME" "$DB_NAME" "$home" "$data" "$planned_home" > "$record/layout"
  getent passwd dmdba > "$record/account"
  getent group dinstall | cut -d: -f3 > "$record/gid"
  if (( made_user )); then : > "$record/remove-user"; fi
  if (( made_group )); then : > "$record/remove-group"; fi
  for entry in "${owned_dirs[@]}"; do
    record_object tree "${entry#* }" "${entry%% *}"
  done
  for entry in ${parent_dirs[@]+"${parent_dirs[@]}"}; do
    record_object empty "${entry#* }" "${entry%% *}"
  done
  if [[ -n $new_user_home ]]; then record_object empty "$new_user_home" "$new_home_id"; fi
  if [[ -f $record/absent ]]; then
    while IFS= read -r -d '' candidate; do
      [[ ! -L $candidate ]] || die "安装期间出现符号链接：$candidate"
      if [[ -d $candidate ]]; then
        record_object empty "$candidate"
      elif [[ -f $candidate ]]; then
        record_object file "$candidate"
      fi
    done < "$record/absent"
  fi
  record_object file "$credentials"
  record_object file "$install_log"
  if (( ! secondary )) && [[ -e $svc_config ]]; then record_object file "$svc_config"; fi
  if [[ -f $record/restore-profile ]]; then
    if [[ -z $new_user_home ]]; then record_object account-home "$planned_home"; fi
    if [[ -f $planned_home/.bash_profile ]]; then
      runuser -u dmdba -- sha256sum -- "$planned_home/.bash_profile" | cut -d' ' -f1 > "$record/profile.sha256"
    fi
  fi
  if (( added_auth_member )); then
    getent group dmdba | cut -d: -f3 > "$record/auth-group"
    printf '%s\n' "$made_auth_group" >> "$record/auth-group"
  fi
  printf '2\n' > "$record/version"
  record_checksums > "$record/complete.pending"
  mv -- "$record/complete.pending" "$record/complete"
}
