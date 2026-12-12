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
     $(stat -c '%d:%i' -- "$leaf") == "$identity" ]] || die "对象已改变：$target"
  case $kind in
    tree) rm -rf --one-file-system -- "$leaf" ;;
    empty)
      rmdir --ignore-fail-on-non-empty -- "$leaf"
      if [[ -d $leaf ]]; then printf '  保留非空目录：%s\n' "$target"; fi ;;
    file) rm -f -- "$leaf" ;;
  esac
)
