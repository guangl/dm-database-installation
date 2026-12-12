incomplete_check() {
  if (( check_only && EUID != 0 )); then
    report "未检查：$1，请以 root 身份运行 --check 复核。"
  else
    die "无法检查：$1"
  fi
}

check_target_paths() {
  local target canonical ancestor
  for target in "$DM_INSTALL_DIR" "$DM_DATA_DIR"; do
    [[ $target == /* && $target != *$'\n'* && $target != *$'\r'* && $target != *'#'* ]] || die "安装路径须为不含换行或 # 的绝对路径：$target"
    canonical=$(realpath -m -- "$target") || die "无法解析路径：$target"
    [[ $canonical != *$'\n'* && $canonical != *$'\r'* && $canonical != *'#'* ]] ||
      die "实际安装路径含有换行或 #：$canonical"
    ancestor=$target
    while [[ $ancestor != / && ! -e $ancestor && ! -L $ancestor ]]; do ancestor=$(dirname -- "$ancestor"); done
    [[ ! -L $target && ! -e $canonical ]] || die "路径已存在：$target"
    [[ -d $ancestor && -x $ancestor ]] || incomplete_check "目标路径 $target"
  done
  home=$(realpath -m -- "$DM_INSTALL_DIR")
  data=$(realpath -m -- "$DM_DATA_DIR")
  [[ $home != "$data" && $home != "$data/"* ]] || die "软件目录不能等于实例目录或位于实例目录内"
}

check_neighbor() {
  local proposed_home=$home proposed_data=$data
  # read_layout 在本函数的局部作用域中读取邻居，保留本次安装的目标。
  local record=$1 instance db home data account_home target existing port ini
  [[ ! -e $record/removing ]] || die "安装记录正在卸载：$record"
  verify_record
  read_layout
  [[ $INSTANCE_NAME != "$instance" ]] || die "实例名已存在：$instance"
  for target in "$proposed_home" "$proposed_data"; do
    for existing in "$home" "$data"; do
      [[ $target != "$existing" && $target != "$existing/"* && $existing != "$target/"* ]] ||
        die "目标目录与已有实例重叠：$target"
    done
  done
  ini=$data/$db/dm.ini
  check_ini_name "$ini" "$instance"
  port=$(ini_setting "$ini" PORT_NUM) || die "已有实例 $instance 的 PORT_NUM 缺失或重复"
  valid_port "$port" || die "已有实例 $instance 的 PORT_NUM 无效"
  [[ $port != "$PORT_NUM" ]] || die "TCP $PORT_NUM 已分配给 $instance"
}

check_shared_account() {
  local current gid groups
  current=$(getent passwd dmdba) && [[ $current == "$(cat "$registry/account")" ]] ||
    die '共享账户 dmdba 缺失或已改变'
  gid=$(getent group dinstall | cut -d: -f3) && [[ $gid == "$(cat "$registry/gid")" ]] ||
    die '共享组 dinstall 缺失或已改变'
  check_dmdba
  groups=$(id -Gn dmdba) && [[ " $groups " == *" dmdba "* ]] ||
    die '共享账户 dmdba 的认证组成员关系已改变'
  if [[ -f $registry/auth-group ]]; then
    gid=$(getent group dmdba | cut -d: -f3) && [[ $gid == "$(head -1 "$registry/auth-group")" ]] ||
      die '共享认证组 dmdba 缺失或已改变'
  fi
}

check_install_target() {
  local check_unit listeners state

  unit="DmService${INSTANCE_NAME}.service"
  registry=/var/lib/dm8-standalone-install
  record=$registry
  secondary=0
  credentials=/root/dm8-initial-passwords
  svc_config=/etc/dm_svc.conf
  check_target_paths
  if [[ -d $registry && ! -L $registry && ! -x $registry ]]; then
    incomplete_check "安装记录 $registry"
  elif [[ -e $registry || -L $registry ]]; then
    [[ ! -L $registry && -f $registry/complete && ! -e $registry/removing ]] || die "已有安装记录不完整或正在卸载：$registry"
    secondary=1
    record=$registry/$INSTANCE_NAME.install
    credentials=$credentials-$INSTANCE_NAME
    local saved
    if [[ -n ${ZSH_VERSION:-} ]]; then setopt localoptions nonomatch; fi
    for saved in "$registry" "$registry"/*.install; do
      [[ -e $saved || -L $saved ]] || continue
      check_neighbor "$saved"
    done
    check_shared_account
  fi

  if [[ ! -x ${credentials%/*} ]]; then
    incomplete_check "凭据路径 $credentials"
  elif [[ -e $credentials || -L $credentials ]]; then
    die "路径已存在：$credentials"
  fi

  for check_unit in "$unit" DmAPService.service; do
    if state=$(unit_state "$check_unit"); then
      if (( secondary )) && [[ $check_unit == DmAPService.service ]]; then
        [[ $state == loaded ]] || die "共享服务状态异常：$check_unit"
      elif [[ $check_unit != DmAPService.service || ! -d $registry || -x $registry ]]; then
        [[ $state == not-found ]] || die "服务已存在：$check_unit"
      fi
    else
      incomplete_check "服务 $check_unit"
    fi
  done
  if (( secondary )); then
    [[ -f $svc_config && ! -L $svc_config ]] || die "缺少共享达梦配置：$svc_config"
  elif [[ ! -d $registry || -x $registry ]]; then
    [[ ! -e $svc_config && ! -L $svc_config ]] || die "检测到已有达梦系统配置：$svc_config"
  fi
  if listeners=$(ss -H -ltn "sport = :$PORT_NUM"); then
    [[ -z $listeners ]] || die "TCP $PORT_NUM 已被占用"
  else
    incomplete_check "TCP $PORT_NUM 监听状态"
  fi
}
