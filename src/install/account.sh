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

make_parents() {
  local directory=$1

  [[ ! -d $directory ]] || return 0
  make_parents "$(dirname -- "$directory")"
  mkdir -- "$directory"
  # 新目录放在队首，回退时先移除子目录，再用 rmdir 清理空的父目录。
  parent_dirs=("$directory" ${parent_dirs[@]+"${parent_dirs[@]}"})
}

make_install_dir() {
  local directory=$1 identity

  make_parents "$(dirname -- "$directory")"
  mkdir -m 0750 -- "$directory"
  identity=$(stat -c '%d:%i' -- "$directory")
  owned_dirs=("$identity $directory" ${owned_dirs[@]+"${owned_dirs[@]}"})
  chown dmdba:dinstall "$directory"
}

prepare_directories() {
  local target

  home=$(realpath -m -- "$DM_INSTALL_DIR")
  data=$(realpath -m -- "$DM_DATA_DIR")
  [[ $home != "$data" ]] || die "软件目录与数据目录须不同"
  for target in "$home" "$data" "$credentials"; do
    [[ ! -e $target && ! -L $target ]] || die "路径已存在，请核对已有安装：$target"
  done
  cd /
  runuser -u dmdba -- test -x "$media" || die "dmdba 无法执行安装介质，请检查挂载选项和目录权限"

  [[ $home != "$data/"* ]] || die "软件目录不能位于实例数据目录内"
  make_install_dir "$home"
  if [[ $data != "$home/"* ]]; then
    make_install_dir "$data"
  fi
}
