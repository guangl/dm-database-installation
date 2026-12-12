check_shared_services() {
  local installed loaded other service start

  installed=$(systemctl list-unit-files --no-legend --no-pager 'Dm*.service')
  loaded=$(systemctl list-units --all --plain --no-legend --no-pager 'Dm*.service')
  other=$(printf '%s\n' "$installed" "$loaded" | awk -v unit="$unit" -v secondary="$secondary" '
    $1 ~ /^Dm.*\.service$/ && $1 != unit && (secondary || $1 != "DmAPService.service") && !seen[$1]++ {print $1}')
  if (( ! secondary )); then
    [[ -z $other ]] || die "检测到其他达梦服务，请核对共享安装：$other"
    return
  fi
  while IFS= read -r service; do
    [[ -n $service ]] || continue
    start=$(systemctl show -p ExecStart "$service") || die "无法核对服务：$service"
    [[ $start != *"$home/"* && $start != *"$data/"* ]] || die "其他服务依赖此安装：$service"
  done <<< "$other"
}

# 单元文件既可能被原地编辑，也可能在相同路径被替换。
unit_file_snapshot() {
  local file=$1 identity digest
  [[ -f $file && ! -L $file ]] || return 1
  identity=$(stat -c '%d:%i' -- "$file") || return 1
  digest=$(sha256sum < "$file") || return 1
  printf '%s:%s %s' "$identity" "${digest%% *}" "$file"
}

inspect_unit() {
  local name=$1 state fragment
  state=$(unit_state "$name") || return 1
  [[ $state != not-found ]] || return 0
  [[ $state == loaded ]] || die "无法核对服务状态：$name"
  unit_belongs_to_install "$name" || die "服务启动路径与安装目录不符：$name"
  fragment=$(systemctl show -p FragmentPath "$name") || return 1
  fragment=${fragment#FragmentPath=}
  case $fragment in
    "/usr/lib/systemd/system/$name"|"/lib/systemd/system/$name"|"/etc/systemd/system/$name") ;;
    *) die "无法识别服务文件：$fragment" ;;
  esac
  unit_file_snapshot "$fragment"
}

preview_services() {
  server_unit=$(inspect_unit "$unit") || die "无法检查 $unit"
  ap_unit=''
  if (( ! secondary )); then ap_unit=$(inspect_unit DmAPService.service) || die '无法检查 DmAPService'; fi
  printf '【卸载目标】\n  实例名称：%s\n  数据库名：%s\n  软件目录：%s\n  数据目录：%s\n  实例配置：%s\n' \
    "$instance" "$db" "$home" "$data" "$data/$db/dm.ini"
  printf '\n【服务处理】\n'
  if [[ -n $server_unit ]]; then
    printf '  停止并注销：%s\n' "${server_unit#* }"
  else
    printf '  已注销：%s\n' "$unit"
  fi
  if (( secondary )); then
    echo '  保留共享服务：DmAPService.service'
  elif [[ -n $ap_unit ]]; then
    printf '  停止并注销：%s\n' "${ap_unit#* }"
  else
    echo '  已注销：DmAPService.service'
  fi
}

stop_services() {
  local snapshot
  for snapshot in "$server_unit" "$ap_unit"; do
    [[ -n $snapshot ]] || continue
    printf '  正在停止：%s\n' "${snapshot##*/}"
    systemctl stop "${snapshot##*/}"
  done
}

recheck_unit() {
  local name=$1 expected=$2 current active
  current=$(inspect_unit "$name") || die "无法复核服务：$name"
  [[ $current == "$expected" ]] || die "服务在停服期间发生变化：$name"
  [[ -n $current ]] || return 0
  active=$(systemctl show -p ActiveState "$name") || die "无法确认服务已停止：$name"
  [[ $active == ActiveState=inactive || $active == ActiveState=failed ]] || die "服务未停止：$name"
}

remove_services() {
  local snapshot file name current
  # 在注销任何一项之前，对已停服及预检时已缺失的服务一起复核。
  recheck_unit "$unit" "$server_unit"
  if (( ! secondary )); then recheck_unit DmAPService.service "$ap_unit"; fi
  for snapshot in "$server_unit" "$ap_unit"; do
    [[ -n $snapshot ]] || continue
    file=${snapshot#* }
    name=${file##*/}
    printf '  正在注销：%s\n' "$name"
    systemctl disable "$name"
    current=$(unit_file_snapshot "$file") || die "无法复核服务文件：$file"
    [[ $current == "$snapshot" ]] || die "服务文件已改变：$file"
    rm -f -- "$file"
    systemctl daemon-reload
    [[ $(unit_state "$name") == not-found ]] || die "服务注销失败：$name"
  done
}
