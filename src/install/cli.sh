set +x
# 保留原始标准错误。安装输出重定向到日志后，report 仍可向终端显示进度。
exec 3>&2
install_log=''
stage='预检'
digits='^[0-9]+$'
rollback_armed=0

# 可直接修改默认值，或以 sudo env 传入同名变量。
DM_INSTALL_DIR=${DM_INSTALL_DIR:-}    # 留空使用 dmdba 主目录下的 dmdbms
DM_DATA_DIR=${DM_DATA_DIR:-}          # 留空使用软件目录下的 data
DB_NAME=${DB_NAME:-DAMENG}
INSTANCE_NAME=${INSTANCE_NAME:-DMSERVER}
PORT_NUM=${PORT_NUM:-5236}
CHARSET=${CHARSET:-1}                # 0 GB18030，1 UTF-8
AUTO_ADJ_PARA=${AUTO_ADJ_PARA:-0}     # 0 关闭 INI 参数自动调优，1 开启
CASE_SENSITIVE=${CASE_SENSITIVE:-Y}  # Y 或 N
readonly PAGE_SIZE=32                # 固定 32 KB
readonly EXTENT_SIZE=32              # 固定每簇 32 页
LOG_SIZE=${LOG_SIZE:-}               # MB，留空采用安装介质默认值

report() {
  printf '%s\n' "$@" >&3
  if [[ -n $install_log ]]; then
    printf '%s\n' "$@" >> "$install_log"
  fi
}

die() {
  report "$*"
  exit 1
}

parse_args() {
  local original_count=$#

  check_only=0
  force=0
  while (( $# )); do
    case $1 in
      --check) check_only=1 ;;
      --force) force=1 ;;
      --)
        shift
        break ;;
      -*) die "未知选项：$1（支持 --check 和 --force）" ;;
      *) break ;;
    esac
    shift
  done
  option_count=$((original_count - $#))
}

open_install_log() {
  if (( ! check_only )) && (( EUID == 0 )) && [[ -z $install_log ]] &&
     command -v date >/dev/null && command -v mktemp >/dev/null &&
     command -v uname >/dev/null && [[ $(uname -s) == Linux ]]; then
    install_log=$(mktemp --suffix=.log "/var/log/dm8-install-$(date +%Y%m%d)-XXXXXXXX")
    printf '本次安装日志（含初始密码）：%s\n' "$install_log" >&2
    exec >> "$install_log" 2>&1
    printf '安装开始：%s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"
  fi
}

validate_settings() {
  local valid_port valid_log

  [[ $# -le 1 ]] || die "用法：$script_name [--check] [--force] [DMInstall.bin 或 ISO 路径]"
  valid_port='^[1-9][0-9]{0,4}$'
  [[ $DB_NAME =~ $instance_name_pattern && $INSTANCE_NAME =~ $instance_name_pattern ]] || die "库名和实例名须以字母开头，只含字母、数字、下划线，最多 32 字符"
  [[ $PORT_NUM =~ $valid_port ]] && (( PORT_NUM <= 65535 )) || die "端口应为 1–65535"
  # 建库时会把该值写入 dminit 控制文件。本脚本只接受 0（GB18030）和 1（UTF-8）。
  [[ $CHARSET == [01] ]] || die "CHARSET 仅支持 0（GB18030）或 1（UTF-8）"
  [[ $AUTO_ADJ_PARA == [01] ]] || die "AUTO_ADJ_PARA 应为 0 或 1"
  [[ $CASE_SENSITIVE == [YN] ]] || die "CASE_SENSITIVE 应为 Y 或 N"

  if [[ -n $LOG_SIZE ]]; then
    valid_log='^[1-9][0-9]{2,3}$'
    [[ $LOG_SIZE =~ $valid_log ]] && (( LOG_SIZE >= 256 && LOG_SIZE <= 8192 )) || die "LOG_SIZE 应为 256–8192 MB"
  fi
}

report_install_target() {
  report '' '【安装目标】' \
    "  主机平台：$os_id${version:+ $version} / $cpu" \
    "  安装介质：$image" \
    "  数据库名：$DB_NAME" \
    "  实例名称：$INSTANCE_NAME" \
    "  监听端口：$PORT_NUM" \
    "  软件目录：$home" \
    "  数据目录：$data"
}

report_instance() {
  # 凭据只追加到本次安装的私有日志。
  printf '\n[本次安装生成的初始密码（明文）]\nSYSDBA=%s\nSYSAUDITOR=%s\n' "$dba" "$auditor" >> "$install_log"
  report '' '【连接与维护】' \
    "  操作系统登录：sudo -H -u dmdba /bin/bash -l" \
    "  加载本实例环境：$env_command" \
    "  本机认证登录：disql /@localhost:$PORT_NUM as sysdba" \
    "  本机连接：127.0.0.1:$PORT_NUM" \
    "  服务状态：systemctl status $unit" \
    "  配置文件：$ini" \
    "  初始密码文件：$credentials（首次登录请改密）" \
    "  安装日志：$install_log（含初始密码）"
}
