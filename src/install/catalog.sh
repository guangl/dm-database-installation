catalog=https://raw.githubusercontent.com/guangl/dm-database-installation/media-catalog/catalog.tsv

fetch() {
  curl --fail --silent --show-error --proto '=https' --connect-timeout 15 --retry 2 "$@"
}

catalog_product() {
  local product model_text
  case $cpu in
    x86_64) product=X86 ;;
    aarch64|loongarch64)
      model_text=$(LC_ALL=C lscpu)
      case $model_text in
        *[Kk]unpeng*920*) product=鲲鹏920 ;;
        *[Pp]hytium*2000*) product=飞腾2000 ;;
        *5000*)
          [[ $cpu == loongarch64 ]] || return 1
          product=龙芯5000 ;;
        *) die "无法从 CPU 型号匹配官方开发版" ;;
      esac ;;
  esac
  printf '%s' "$product"
}

fetch_catalog() {
  local snapshot
  # 主地址传输中断时，丢弃不完整内容，只使用备用地址的完整响应。
  if ! snapshot=$(fetch --retry 0 --max-time 10 "$catalog"); then
    snapshot=$(fetch --max-time 15 -H 'Accept: application/vnd.github.raw+json' \
      'https://api.github.com/repos/guangl/dm-database-installation/contents/catalog.tsv?ref=media-catalog') || return 1
  fi
  printf '%s\n' "$snapshot"
}

match_catalog() {
  LC_ALL=C awk -F '\t' -v cpu="$1" -v primary="$2" -v fallback="$3" '
    tolower($1) == tolower(cpu) {
      if (NF != 3) { invalid = 1; next }
      key = tolower($2)
      count[key]++
      urls[key] = $3
    }
    END {
      key = tolower(primary)
      if (!count[key] && fallback != "") key = tolower(fallback)
      url = urls[key]
      if (invalid || count[key] != 1 || url !~ /^https:\/\/download[.]dameng[.]com\/eco\/adapter\/DM8\/[A-Za-z0-9._\/-]+$/ || index(url, "..")) exit 1
      print url
    }'
}

resolve_download() {
  local product os_label fallback_label=''
  product=$(catalog_product) || return 1
  case $os_id in
    debian)
      os_label=debian$version
      if [[ $cpu == x86_64 ]]; then
        os_label=rhel7
        fallback_label=CentOS7
      fi ;;
    arch)
      os_label=CentOS7
      fallback_label=rhel7 ;;
    rhel) os_label=rhel$major ;;
    centos) os_label=CentOS$major ;;
    ubuntu) os_label=Ubuntu$major ;;
    uos) os_label="uos$major" ;;
    kylin)
      os_label=kylin$major
      local release_text
      release_text="$os_info $(cat /etc/kylin-release 2>/dev/null || true)"
      local service_pack
      service_pack=$(printf '%s' "$release_text" | tr '[:lower:]' '[:upper:]' | grep -oE 'SP[0-9]+' | head -1) || service_pack=''
      if [[ -n $service_pack ]]; then
        os_label="$os_label$service_pack"
      fi ;;
    *) os_label="$os_id$version" ;;
  esac
  fetch_catalog | match_catalog "$product" "$os_label" "$fallback_label"
}
