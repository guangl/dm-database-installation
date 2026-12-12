check_mounts() {
  local target=$1 id parent device root_name name rest
  while read -r id parent device root_name name rest; do
    printf -v name '%b' "$name"
    [[ $name != "$target" && $name != "$target/"* ]] || die "目录含有挂载：$name"
  done < /proc/self/mountinfo
}

# 固定父目录后再核对并操作叶节点，避免祖先目录改名后解析到别处。
remove_object() (
  local kind=$1 identity=$2 target=$3 leaf=${3##*/} parent
  cd -P -- "$(dirname -- "$target")"
  parent=$(pwd -P)
  [[ ${parent%/}/$leaf == "$target" && ! -L $leaf &&
     $(object_identity "$leaf") == "$identity" ]] || die "对象已改变：$target"
  case $kind in
    tree) rm -rf --one-file-system -- "$leaf" ;;
    empty) rmdir -- "$leaf" ;;
    file) rm -f -- "$leaf" ;;
  esac
)

preview_object() {
  local kind=$1 target=$2 label
  case $kind in
    tree) label='删除目录及其内容' ;;
    empty) label='移除空目录' ;;
    file) label='删除文件' ;;
    account-home) label='核对账户主目录' ;;
  esac
  printf '  %s：%s\n' "$label" "$target"
}

process_objects() {
  local action=$1 kind identity target
  while IFS= read -r -d '' kind; do
    IFS= read -r -d '' identity && IFS= read -r -d '' target || die '安装记录被截断'
    [[ $target == /* && $target != / ]] || die '安装记录中的路径无效'
    if [[ ! -e $target && ! -L $target ]]; then continue; fi
    [[ $(realpath -e -- "$target") == "$target" && $(object_identity "$target") == "$identity" ]] ||
      die "对象已被替换：$target"
    case $kind in
      tree|empty) check_mounts "$target" ;;
      file|account-home) ;;
      *) die '无法识别安装记录中的对象';;
    esac
    case $action in
      preview) preview_object "$kind" "$target" ;;
      check) ;;
      remove)
        if [[ $kind != account-home ]]; then
          remove_object "$kind" "$identity" "$target"
        fi ;;
      *) die "未知的文件操作：$action" ;;
    esac
  done < "$record/objects"
}
