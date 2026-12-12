read_zip() {
  env -u UNZIP -u UNZIPOPT -u ZIPINFO -u ZIPINFOOPT LC_ALL=C unzip "$@"
}

select_zip_payload() {
  LC_ALL=C awk '
    $4 ~ /^[0-9]+$/ && $8 ~ /^[0-9]+\.[0-9]+$/ {
      name = $0
      for (i = 1; i <= 8; i++) sub(/^[[:space:]]*[^[:space:]]+/, "", name)
      sub(/^[[:space:]]+/, "", name)
      key = tolower(name)
      if (key ~ /[.]iso$/ || name ~ /(^|\/)DMInstall[.]bin$/) {
        count++
        member = name
        bytes = $4
        kind = key ~ /[.]iso$/ ? "iso" : "bin"
      }
      if (key ~ /_sha256[.]txt$/) {
        checksums[key] = name
        sizes[key] = $4
        duplicates[key]++
      }
    }
    END {
      if (count != 1) {
        print count ? "ZIP 中含有多个安装介质" : "ZIP 中缺少安装介质" > "/dev/stderr"
        exit 1
      }
      key = tolower(member) "_sha256.txt"
      if (duplicates[key] > 1 || sizes[key] > 8192) {
        print "异常的 SHA256 校验文件" > "/dev/stderr"
        exit 1
      }
      printf "%s\t%s\t%s\t%s\n", kind, bytes, member, checksums[key]
    }'
}

extract_zip_media() {
  local archive=$media_dir/package listing selection member checksum payload_bytes actual_digest

  listing=$(read_zip -Z -l -T "$archive")
  selection=$(printf '%s\n' "$listing" | select_zip_payload) || die "无法选定 ZIP 中的安装介质"
  IFS=$'\t' read -r media_type payload_bytes member checksum <<< "$selection"
  case $member$checksum in
    *[\*\?\[\\]*) die "ZIP 介质或校验文件包含 unzip 通配符" ;;
  esac
  (( ${#payload_bytes} <= 19 )) &&
    [[ ${#payload_bytes} != 19 || $payload_bytes < 4611686018427387905 ]] ||
    die "异常的介质长度"

  check_space "$(((payload_bytes + 1048575) / 1048576))"
  printf '正在解包并检查介质：%s\n' "$media_type" >&2
  media=$media_dir/payload
  # 只输出选中的条目，写入固定文件，避免使用 ZIP 条目决定落盘路径。
  (umask 077; read_zip -p "$archive" "$member" | head -c "$((payload_bytes + 1))" > "$media")
  [[ $(stat -c %s -- "$media") == "$payload_bytes" ]] || die "官方 ZIP 的介质大小不符"
  if [[ -n $checksum ]]; then
    (umask 077; read_zip -p "$archive" "$checksum" | head -c 8193 > "$media_dir/checksum")
    [[ $(stat -c %s -- "$media_dir/checksum") -le 8192 ]] || die "异常的 SHA256 校验文件"
    actual_digest=$(sha256sum < "$media")
    LC_ALL=C grep -Eiq "(^|[^[:alnum:]_])${actual_digest%% *}([^[:alnum:]_]|$)" "$media_dir/checksum" ||
      die "官方 ZIP 内的介质 SHA256 校验失败"
  fi
  if [[ $media_type == bin ]]; then
    chmod 0755 "$media"
  fi
}

prepare_media() {
  stage='准备安装临时目录'
  media_dir=$(mktemp -d -- "$DM_INSTALL_TMPDIR/dm8-media.XXXXXXXX")
  chmod 0711 "$media_dir"

  if [[ $media_type == zip ]]; then
    ensure_dependencies unzip:unzip
  fi

  if [[ -n $url ]]; then
    media=$media_dir/package
    stage='下载官方介质'
    report "正在下载达梦开发版（$(((download_bytes + 1048575) / 1048576)) MiB）……"
    fetch -o "$media" "$url"
    [[ $(stat -c %s -- "$media") == "$download_bytes" ]] || die "官方介质下载大小不符"
    if [[ $media_type == bin ]]; then
      chmod 0755 "$media"
    fi
  fi

  if [[ $media_type == zip ]]; then
    stage='解包与校验'
    extract_zip_media
  fi

  if [[ $media_type == iso ]]; then
    check_mount_dependencies
    stage='挂载 ISO 介质'
    check_iso "$media"
    mkdir "$media_dir/iso"
    mount_attempted=1
    mount -t iso9660 -o loop,ro,nodev,nosuid -- "$media" "$media_dir/iso"
    media=$media_dir/iso/DMInstall.bin
    [[ -f $media ]] || die "ISO 根目录缺少 DMInstall.bin"
  fi
  check_binary
}
