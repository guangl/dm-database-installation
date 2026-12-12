process_objects() {
  local action=$1 kind identity target label
  while IFS= read -r -d '' kind; do
    IFS= read -r -d '' identity && IFS= read -r -d '' target || die '安装记录被截断'
    [[ $target == /* && $target != / ]] || die '安装记录中的路径无效'
    if [[ ! -e $target && ! -L $target ]]; then continue; fi
    [[ $(realpath -e -- "$target") == "$target" && $(stat -c '%d:%i' -- "$target") == "$identity" ]] ||
      die "对象已被替换：$target"
    # 旧记录把新建账户的整个主目录标为 tree，也只允许清理空目录。
    if [[ $kind == tree && $target == "$account_home" ]]; then kind=empty; fi
    case $kind in
      tree|empty) check_mounts "$target" ;;
      file|account-home) ;;
      *) die '无法识别安装记录中的对象';;
    esac
    if [[ $action == check ]]; then
      case $kind in
        tree) label='删除目录及其内容' ;;
        empty) label='仅在目录为空时移除' ;;
        file) label='删除文件' ;;
        account-home) label='核对账户主目录' ;;
      esac
      printf '  %s：%s\n' "$label" "$target"
    elif [[ $kind != account-home ]]; then
      remove_object "$kind" "$identity" "$target"
    fi
  done < "$record/objects"
}
