verify_record() {
  [[ -f $record/complete ]] || die "安装记录不完整：$record"
  (cd -- "$record" && sha256sum --check --status complete) || die '安装记录校验失败'
}
