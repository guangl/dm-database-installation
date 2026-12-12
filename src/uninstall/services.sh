check_shared_services() {
  local installed loaded other service start

  # DmAPService 和软件由本机各实例共享。检查已安装及仅加载的服务。
  installed=$(systemctl list-unit-files --no-legend --no-pager 'Dm*.service')
  loaded=$(systemctl list-units --all --plain --no-legend --no-pager 'Dm*.service')
  other=$(printf '%s\n' "$installed" "$loaded" | awk -v unit="$unit" '$1 ~ /^Dm.*\.service$/ && $1 != unit && $1 != "DmAPService.service" {print $1}')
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

inspect_unit() {
  local name=$1 state fragment start

  state=$(unit_state "$name") || return 1
  # 已注销的服务返回空路径，后续可以继续处理另一项服务。
  [[ $state != not-found ]] || return 0
  [[ $state == loaded ]] || die "无法核对服务状态：$name"
  # 先核对服务程序属于本次安装，再核对单元文件路径；通过两项检查才允许删除该文件。
  start=$(systemctl show -p ExecStart "$name") || return 1
  [[ $start == *"{ path=$home/bin/${name%.service} ;"* ]] || die "服务启动路径与安装目录不符：$name"
  fragment=$(systemctl show -p FragmentPath "$name") || return 1
  fragment=${fragment#FragmentPath=}
  case $fragment in
    "/usr/lib/systemd/system/$name"|"/lib/systemd/system/$name"|"/etc/systemd/system/$name") ;;
    *) die "无法识别服务文件：$fragment" ;;
  esac
  printf '%s' "$fragment"
}

inspect_services() {
  server_file=$(inspect_unit "$unit") || die "无法检查 $unit"
  ap_file=''
  if (( ! secondary )); then
    ap_file=$(inspect_unit DmAPService.service) || die '无法检查 DmAPService'
  fi
}

preview_unit() {
  local name=$1 file=$2
  if [[ -n $file ]]; then
    printf '  停止并注销：%s\n' "$file"
  else
    printf '  已注销：%s\n' "$name"
  fi
}

preview_services() {
  printf '\n【服务处理】\n'
  preview_unit "$unit" "$server_file"
  if (( secondary )); then
    echo '  保留共享服务：DmAPService.service'
  else
    preview_unit DmAPService.service "$ap_file"
  fi
}

remove_services() {
  local file name state

  for file in "$server_file" "$ap_file"; do
    [[ -n $file ]] || continue
    name=${file##*/}
    printf '  正在停止并注销：%s\n' "$name"
    systemctl stop "$name"
    systemctl disable "$name"
    rm -f -- "$file"
    systemctl daemon-reload
    state=$(unit_state "$name") && [[ $state == not-found ]] || die "服务注销失败：$name"
  done
}
