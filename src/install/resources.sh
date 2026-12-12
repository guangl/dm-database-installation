resolve_directories() {
  local base_home account

  # 查询已登记或将由 useradd 使用的主目录，无需创建账户。
  if account=$(getent passwd dmdba); then
    check_dmdba
    planned_home=$(printf '%s\n' "$account" | cut -d: -f6)
    [[ $planned_home == /* && -d $planned_home ]] || die '无法确定 dmdba 的主目录'
  else
    [[ $? == 2 ]] || die '无法查询 dmdba 账户'
    base_home=$(PATH="$PATH:/usr/sbin:/sbin" useradd -D | sed -n 's/^HOME=//p')
    [[ $base_home == /* ]] || die "无法确定新用户主目录"
    planned_home=$base_home/dmdba
  fi
  DM_INSTALL_DIR=${DM_INSTALL_DIR:-$planned_home/dmdbms}
  DM_DATA_DIR=${DM_DATA_DIR:-$DM_INSTALL_DIR/data}
  DM_INSTALL_TMPDIR=${DM_INSTALL_TMPDIR:-/tmp}
  [[ -d $DM_INSTALL_TMPDIR ]] || die "安装临时目录不存在：$DM_INSTALL_TMPDIR"
  export DM_INSTALL_TMPDIR
}

# --force 仅允许 CPU、可用内存和磁盘空间低于阈值；平台与介质仍须匹配。
resource_shortfall() {
  (( force )) || die "$1"
  report "警告：$1，已按 --force 继续。"
}

check_cpu_memory() {
  local min_cpu min_memory integer cores mem_kib

  min_cpu=${DM_MIN_CPU:-2}
  min_memory=${DM_MIN_AVAILABLE_MEMORY_MIB:-1024}
  integer='^[1-9][0-9]{0,7}$'
  [[ $min_cpu =~ $integer && $min_memory =~ $integer ]] || die "CPU 和内存预检阈值须为正整数（最多八位）"
  cores=$(nproc)
  mem_kib=$(awk '$1 == "MemAvailable:" && $3 == "kB" {print $2}' /proc/meminfo)
  [[ $cores =~ $digits && $mem_kib =~ $digits ]] || die "无法读取有效 CPU 数或 MemAvailable"
  printf 'CPU 可用 %s 个逻辑处理器，要求 %s；可用内存 %s MiB，要求 %s MiB。\n' "$cores" "$min_cpu" "$((mem_kib / 1024))" "$min_memory"
  (( cores >= min_cpu && mem_kib >= min_memory * 1024 )) || resource_shortfall "CPU 或可用内存不足"
}

disk_budget() {
  local dest=$1 required_mib=$2 probe dev free_kib

  [[ $dest == /* ]] || die "目录须为绝对路径：$dest"
  probe=$(realpath -m -- "$dest") || return 1
  while [[ ! -d $probe ]]; do probe=$(dirname -- "$probe"); done
  dev=$(stat -c %d -- "$probe") || return 1
  free_kib=$(LC_ALL=C df -k --output=avail -- "$probe" | awk 'END {print $1}') || return 1
  [[ $dev =~ $digits && $free_kib =~ $digits ]] || die "无法检查可用磁盘空间：$dest"
  printf '磁盘预算 %s MiB：%s（设备 %s）\n' "$required_mib" "$dest" "$dev" >&2
  printf '%s %s %s\n' "$dev" "$free_kib" "$required_mib"
}

check_space() {
  local software_budget data_budget temp_budget

  software_budget=$(disk_budget "$DM_INSTALL_DIR" 5120)
  data_budget=$(disk_budget "$DM_DATA_DIR" "$((2048 + 2 * ${LOG_SIZE:-4096}))")
  # ZIP 下载前先预留压缩包；拿到目录后按实际解压大小再校验。
  temp_budget=$(disk_budget "$DM_INSTALL_TMPDIR" "$((2048 + $1))")
  # 多个目录可能落在同一文件系统上，需要按设备合计用量，再与该设备的可用空间比较。
  if printf '%s\n' "$software_budget" "$data_budget" "$temp_budget" | awk '
    {dev=$1; need[dev]+=$3; if (!(dev in avail) || $2 < avail[dev]) avail[dev]=$2}
    END {for (d in need) {
      printf "设备 %s：可用 %.0f MiB，合计需要 %.0f MiB。\n", d, int(avail[d]/1024), need[d]
      if (avail[d] < need[d]*1024) failed=1
    } exit (failed ? 42 : 0)}
  '; then
    return 0
  else
    [[ $? == 42 ]] || die "无法汇总磁盘可用空间"
    resource_shortfall "磁盘可用空间不足"
  fi
}
