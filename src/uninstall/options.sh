# 单机开发环境。整段输入解析完成后才执行，避免截断的下载开始停服。

set -euo pipefail
script_name=$0

die() {
  printf '%s\n' "$*" >&2
  exit 1
}

usage() {
  printf '%s\n' "用法：sudo bash $script_name [--check | --yes]" \
    '  --check  预览卸载范围（默认）' \
    '  --yes    停止实例，永久删除本次安装的软件和数据库'
}

parse_args() {
  case ${1:---check} in
    --help|-h)
      usage
      exit 0 ;;
    --check|--yes) mode=${1:---check} ;;
    *)
      usage >&2
      exit 1 ;;
  esac
  (( $# <= 1 )) || die '只接受一个选项。'
}
