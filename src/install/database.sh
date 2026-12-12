generate_password() {
  local random

  random=$(od -An -tx1 -N16 /dev/urandom | tr -d '[:space:]') || return 1
  [[ $random =~ ^[a-f0-9]{32}$ ]] || return 1
  printf 'Dm8_%s' "$random"
}

write_credentials() {
  (umask 077; set -C; : > "$credentials")
  made_credentials=1
  printf 'SYSDBA=%s\nSYSAUDITOR=%s\n' "$dba" "$auditor" > "$credentials"
}

xml_text() {
  printf '%s' "$1" | sed 's/\&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'
}

write_install_config() {
  config=$(mktemp /run/dm8-install.XXXXXXXX)
  cat > "$config" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<DATABASE>
  <LANGUAGE>en</LANGUAGE>
  <TIME_ZONE>+08:00</TIME_ZONE>
  <INSTALL_TYPE>0</INSTALL_TYPE>
  <INSTALL_PATH>$(xml_text "$home")</INSTALL_PATH>
  <INIT_DB>N</INIT_DB>
  <CREATE_DB_SERVICE>N</CREATE_DB_SERVICE>
  <STARTUP_DB_SERVICE>N</STARTUP_DB_SERVICE>
</DATABASE>
XML
  chown dmdba "$config"
}

install_software() {
  write_install_config
  stage='安装软件并初始化数据库'
  report "${stage}：$DB_NAME"
  local vendor_tmpdir=$media_dir/installer
  mkdir -m 0700 -- "$vendor_tmpdir"
  chown dmdba:dinstall "$vendor_tmpdir"
  runuser -u dmdba -- test -w "$vendor_tmpdir" &&
    runuser -u dmdba -- test -x "$vendor_tmpdir" ||
    die "dmdba 无法写入专用安装临时目录：$vendor_tmpdir，请检查 DM_INSTALL_TMPDIR 及其上级目录权限"
  runuser -u dmdba -- env DM_INSTALL_TMPDIR="$vendor_tmpdir" TMPDIR="$vendor_tmpdir" "$media" -q "$config"
}

initialize_database() {
  # 建库参数由 dminit 读取。部分介质会忽略安装 XML 中的 AUTO_ADJ_PARA。
  rm -f -- "$config"
  config=$(mktemp /run/dm8-install.XXXXXXXX)
  cat > "$config" <<CTL
DB_NAME=$DB_NAME
SYSTEM_PATH=$data
PAGE_SIZE=$PAGE_SIZE
EXTENT_SIZE=$EXTENT_SIZE
CHARSET=$CHARSET
CASE_SENSITIVE=$CASE_SENSITIVE
AUTO_ADJ_PARA=$AUTO_ADJ_PARA
${LOG_SIZE:+LOG_SIZE=$LOG_SIZE}
SYSDBA_PWD=$dba
SYSAUDITOR_PWD=$auditor
[$INSTANCE_NAME]
PORT_NUM=$PORT_NUM
CTL
  chown dmdba "$config"
  runuser -u dmdba -- env LD_LIBRARY_PATH="$home/bin" "$home/bin/dminit" "CONTROL=$config"
}
