read_record() {
  registry=/var/lib/dm8-standalone-install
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
      [[ ! -e $child ]] || die "请先卸载依赖共享服务的实例：${child##*/}"
    done
  fi
  [[ -d $record && ! -L $record && $(stat -c '%u:%a' "$record") == 0:700 ]] ||
    die '缺少可信的安装记录。旧版安装请按 README 核对后手动卸载。'
  verify_record
  has_profile_backup=0
  if [[ -f $record/profile.tar ]]; then has_profile_backup=1; fi
  {
    IFS= read -r -d '' instance && IFS= read -r -d '' db &&
    IFS= read -r -d '' home && IFS= read -r -d '' data && IFS= read -r -d '' account_home
  } < "$record/layout" || die '安装布局不完整'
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
  [[ -f $ini && ! -L $ini ]] || die "实例配置无效：$ini"
  awk -v name="$instance" '
    toupper($0) ~ /^[[:space:]]*INSTANCE_NAME[[:space:]]*=/ {
      count++
      sub(/^[^=]*=[[:space:]]*/, "")
      sub(/[;#].*/, "")
      sub(/[[:space:]]+$/, "")
      if ($0 != name) invalid=1
    }
    END {exit (count != 1 || invalid)}
  ' "$ini" || die '实例配置与安装记录不符，INSTANCE_NAME 必须唯一且匹配'
}
