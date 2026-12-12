require_record_directory() {
  [[ -d $1 && ! -L $1 && $(stat -c '%u:%a' -- "$1") == 0:700 ]] ||
    die "缺少可信的安装记录：$1。旧版安装请按 README 核对后手动卸载。"
}

# v2 重新枚举固定范围的文件，可同时发现归属标记被删除和凭空增加。
# 正在卸载等进度标记单独管理，不修改已校验的记录。
record_checksums() (
  local entry
  cd -- "$record" || return 1
  set -- version layout objects account gid
  for entry in profile.tar profile.absent profile.sha256 restore-profile remove-user remove-group auth-group; do
    [[ ! -L $entry ]] || return 1
    if [[ -e $entry ]]; then
      [[ -f $entry ]] || return 1
      set -- "$@" "$entry"
    fi
  done
  sha256sum "$@"
)

verify_record() {
  local expected actual
  require_record_directory "$record"
  [[ -f $record/complete && ! -L $record/complete ]] || die "安装记录不完整：$record"
  if [[ -e $record/version || -L $record/version ]]; then
    [[ -f $record/version && ! -L $record/version && $(cat "$record/version") == 2 ]] || die '安装记录版本无效'
    expected=$(cat "$record/complete")
    actual=$(record_checksums) || die '安装记录校验失败'
    [[ $expected == "$actual" ]] || die '安装记录校验失败'
  else
    (cd -- "$record" && sha256sum --check --status complete) || die '安装记录校验失败'
  fi
}

read_layout() {
  {
    IFS= read -r -d '' instance && IFS= read -r -d '' db &&
    IFS= read -r -d '' home && IFS= read -r -d '' data && IFS= read -r -d '' account_home
  } < "$record/layout" || die '安装布局不完整'
  local valid_name='^[A-Za-z][A-Za-z0-9_]{0,31}$'
  [[ $instance =~ $valid_name && $db =~ $valid_name && $home == /* && $data == /* &&
     $home != / && $data != / && $account_home == /* ]] || die '安装布局无效'
}

# 只接受一个有效配置项，忽略行尾注释，保留值内部的空格和等号供调用者校验。
ini_setting() {
  [[ -f $1 && ! -L $1 ]] || return 1
  LC_ALL=C awk -v key="$2" '
    toupper($0) ~ ("^[[:space:]]*" key "[[:space:]]*=") {
      count++
      sub(/^[^=]*=[[:space:]]*/, "")
      sub(/[;#].*/, "")
      sub(/[[:space:]]+$/, "")
      value=$0
    }
    END {if (count != 1 || value == "") exit 1; print value}
  ' "$1"
}

check_ini_name() {
  [[ $(ini_setting "$1" INSTANCE_NAME) == "$2" ]] ||
    die "实例配置与安装记录不符，INSTANCE_NAME 必须唯一且匹配：$1"
}
