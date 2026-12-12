start_services() {
  stage='注册和启动服务'
  report "正在注册并启动 $unit"
  # 厂商脚本可能在注册服务后报错。提前记录执行阶段，回退时才能检查已创建的服务。
  if (( ! secondary )); then
    root_started=1
    bash "$home/script/root/root_installer.sh"
  fi
  ini=$data/$DB_NAME/dm.ini
  [[ -s $ini ]] || die "未生成实例配置：$ini"
  check_ini_name "$ini" "$INSTANCE_NAME"
  [[ $(ini_setting "$ini" PORT_NUM) == "$PORT_NUM" ]] || die "建库后的 PORT_NUM 与预期不符：$ini"
  registration_started=1
  bash "$home/script/root/dm_service_installer.sh" -t dmserver -p "$INSTANCE_NAME" -dm_ini "$ini"
  systemctl daemon-reload
  systemctl enable --now "$unit"
}

wait_for_service() {
  local i

  for ((i=0; i<60; i++)); do
    if systemctl is-active --quiet "$unit" && bash -c 'exec 3<>"/dev/tcp/127.0.0.1/$1"' _ "$PORT_NUM" 2>/dev/null; then
      return 0
    fi
    sleep 1
  done
  systemctl status --no-pager "$unit" >&2 || true
  die "60 秒内未确认服务就绪，请检查 journalctl -u $unit 和 $home/log"
}

enable_local_osauth() {
  stage='配置本机操作系统认证'
  report "正在为 $INSTANCE_NAME 启用本机 SYSDBA 认证并验证登录"
  runuser -u dmdba -- env LD_LIBRARY_PATH="$home/bin" "$home/bin/disql" /nolog >/dev/null <<SQL || die "写入本机认证参数失败"
WHENEVER SQLERROR EXIT 1
CONNECT SYSDBA/"$dba"@127.0.0.1:$PORT_NUM
SP_SET_PARA_VALUE(2, 'ENABLE_LOCAL_OSAUTH', 1);
EXIT
SQL
  systemctl restart "$unit"
  wait_for_service
}

verify_local_osauth() {
  local result
  stage='验证本机 SYSDBA 登录'
  result=$(runuser -u dmdba -- env LD_LIBRARY_PATH="$home/bin" "$home/bin/disql" /nolog <<SQL
WHENEVER SQLERROR EXIT 1
CONNECT /@localhost:$PORT_NUM AS SYSDBA
SELECT 'DM8_OS_' || 'AUTH_OK' FROM DUAL WHERE USER = 'SYSDBA';
EXIT
SQL
  ) || die "dmdba 使用操作系统身份连接实例失败"
  [[ $result == *DM8_OS_AUTH_OK* ]] || die "未能确认操作系统认证会话的数据库用户为 SYSDBA"
}

expire_passwords() {
  local account password

  stage='设置初始密码过期'
  for account in SYSAUDITOR SYSDBA; do
    password=$auditor
    [[ $account != SYSDBA ]] || password=$dba
    runuser -u dmdba -- env LD_LIBRARY_PATH="$home/bin" "$home/bin/disql" /nolog >/dev/null <<SQL || die "设置 $account 初始密码过期失败"
WHENEVER SQLERROR EXIT 1
CONNECT $account/"$password"@127.0.0.1:$PORT_NUM
ALTER USER "$account" PASSWORD EXPIRE;
EXIT
SQL
  done
}
