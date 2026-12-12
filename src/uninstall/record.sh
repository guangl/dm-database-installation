select_record() {
  record=$registry
  secondary=0
  if [[ -n ${INSTANCE_NAME:-} ]]; then
    [[ $INSTANCE_NAME =~ $instance_name_pattern ]] || die '实例名无效'
    if [[ -d $registry/$INSTANCE_NAME.install ]]; then
      record=$registry/$INSTANCE_NAME.install
      secondary=1
    fi
  fi
  if (( ! secondary )); then
    local child
    if [[ -n ${ZSH_VERSION:-} ]]; then setopt localoptions nonomatch; fi
    for child in "$registry"/*.install; do
      [[ ! -e $child ]] || die "请先卸载依赖共享服务的实例：${child##*/}"
    done
  fi
}

read_record() {
  select_record
  [[ -d $record && ! -L $record && $(stat -c '%u:%a' "$record") == 0:700 ]] ||
    die '缺少可信的安装记录。旧版安装请按 README 核对后手动卸载。'
  [[ -f $record/complete ]] || die "安装记录不完整：$record"
  verify_record_checksum "$record" || die '安装记录校验失败'
  read_layout "$record" || die '安装布局不完整'
  [[ ${INSTANCE_NAME:-$instance} == "$instance" && ${DB_NAME:-$db} == "$db" &&
     $(realpath -m -- "${DM_INSTALL_DIR:-$home}") == "$home" &&
     $(realpath -m -- "${DM_DATA_DIR:-$data}") == "$data" ]] || die '参数与安装记录不符'
  unit=DmService$instance.service
}

check_instance_config() {
  # 卸载中断后配置文件可能已被删除。
  [[ ! -f $record/removing ]] || return 0
  awk -F= -v name="$instance" '
    toupper($1) ~ /^[[:space:]]*INSTANCE_NAME[[:space:]]*$/ {
      sub(/[;#].*/, "", $2); gsub(/[[:space:]]/, "", $2); if ($2 == name) found=1
    }
    END {exit !found}
  ' "$data/$db/dm.ini" || die '实例配置与安装记录不符'
}
