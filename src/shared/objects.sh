object_identity() {
  [[ $1 == /* && $1 != / && ! -L $1 && $(realpath -e -- "$1") == "$1" ]] || return 1
  stat -c '%d:%i' -- "$1"
}

check_mounts() {
  local target=$1 id parent device root_name name rest
  while read -r id parent device root_name name rest; do
    printf -v name '%b' "$name" || return 1
    if [[ $name == "$target" || $name == "$target/"* ]]; then
      printf '目录含有挂载：%s\n' "$name" >&2
      return 1
    fi
  done < /proc/self/mountinfo
}

# 固定父目录后再核对并操作叶节点，避免祖先目录改名后解析到别处。
remove_from_parent() {
  local kind=$1 identity=$2 target=$3 leaf=${3##*/} parent
  # 回退时 errexit 已关闭，每个前置条件必须显式检查。
  [[ $target == /* && $target != / && -n $identity ]] || return 1
  cd -P -- "$(dirname -- "$target")" || return 1
  parent=$(pwd -P) || return 1
  [[ ${parent%/}/$leaf == "$target" && ! -L $leaf &&
     $(stat -c '%d:%i' -- "$leaf") == "$identity" ]] || {
    printf '对象已改变：%s\n' "$target" >&2
    return 1
  }
  case $kind in
    tree)
      check_mounts "$target" || return 1
      rm -rf --one-file-system -- "$leaf" ;;
    empty)
      rmdir --ignore-fail-on-non-empty -- "$leaf" || return 1
      if [[ -d $leaf ]]; then printf '  保留非空目录：%s\n' "$target"; fi ;;
    file) rm -f -- "$leaf" ;;
    *) return 1 ;;
  esac
}

remove_object() {
  # Zsh 的 EXIT 陷阱中子 shell 可能吞掉失败状态。直接调用并保存返回值，
  # 然后离开下一步可能被删除的父目录。安装和卸载均使用绝对路径。
  local rc=0
  remove_from_parent "$@" || rc=$?
  cd / || return 1
  return "$rc"
}
