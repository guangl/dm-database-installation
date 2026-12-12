read_record() {
  registry=/var/lib/dm8-standalone-install
  require_record_directory "$registry"
  record=$registry
  secondary=0
  if [[ -n ${INSTANCE_NAME:-} ]]; then
    [[ $INSTANCE_NAME =~ ^[A-Za-z][A-Za-z0-9_]{0,31}$ ]] || die '实例名无效'
    if [[ -d $registry/$INSTANCE_NAME.install ]]; then
      record=$registry/$INSTANCE_NAME.install
      secondary=1
    fi
  fi
  if (( ! secondary )); then
    local child
    if [[ -n ${ZSH_VERSION:-} ]]; then setopt localoptions nonomatch; fi
    for child in "$registry"/*.install; do
      [[ ! -e $child && ! -L $child ]] || die "请先卸载依赖共享服务的实例：${child##*/}"
    done
  fi
  verify_record
  has_profile_backup=0
  if [[ -f $record/profile.tar ]]; then has_profile_backup=1; fi
  read_layout
  [[ ${INSTANCE_NAME:-$instance} == "$instance" && ${DB_NAME:-$db} == "$db" &&
     $(realpath -m -- "${DM_INSTALL_DIR:-$home}") == "$home" &&
     $(realpath -m -- "${DM_DATA_DIR:-$data}") == "$data" ]] || die '参数与安装记录不符'
  unit=DmService$instance.service
}

check_instance() {
  # 兼容旧版重试记录。仅有停服标记时，数据目录仍在就必须核对配置。
  local ini=$data/$db/dm.ini
  if [[ ! -e $ini && ! -L $ini && -f $record/removing &&
        ( -f $record/removing-files || ( ! -e $data && ! -L $data ) ) ]]; then
    return 0
  fi
  check_ini_name "$ini" "$instance"
}
