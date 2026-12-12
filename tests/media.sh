#!/bin/sh
set -eu
case $DM_INSTALL_TMPDIR in
  "$ROOT"/dm8-media.*/installer) ;;
  *) echo "安装程序没有收到专用临时目录" >&2; exit 22 ;;
esac
[ "$TMPDIR" = "$DM_INSTALL_TMPDIR" ]
[ "$(cat "$ROOT/vendor-tmp-owner")" = "$DM_INSTALL_TMPDIR" ]
[ "$("$GNU_STAT" -c %a -- "$DM_INSTALL_TMPDIR")" = 700 ]
mkdir "$DM_INSTALL_TMPDIR/DMInstall"
printf '%s\n' "$DM_INSTALL_TMPDIR" > "$ROOT/vendor-tmp-used"
echo vendor-install-detail
cp "$2" "$ROOT/observed.xml"
if [ "$SCENARIO" = home_failure ]; then
  echo keep > "$ROOT/dmdba/backup.sql"
  exit 21
fi
[ "$SCENARIO" != media_failure ] || exit 21
mkdir -p "$DM_PATH/bin" "$ROOT/javatmp"
cat > "$DM_PATH/bin/dminit" <<'INIT'
#!/bin/sh
set -eu
ctl=${1#CONTROL=}
cp "$ctl" "$ROOT/observed.ctl"
data=$(sed -n 's/^SYSTEM_PATH=//p' "$ctl")
db=$(sed -n 's/^DB_NAME=//p' "$ctl")
instance=$(sed -n 's/^\[\(.*\)\]$/\1/p' "$ctl")
port=$(sed -n 's/^PORT_NUM=//p' "$ctl")
if [ "$SCENARIO" = wrong_init_port ]; then port=9000; fi
if [ "$SCENARIO" = wrong_init_name ]; then instance=OTHER; fi
mkdir -p "$data/$db"
printf 'INSTANCE_NAME = %s\nPORT_NUM = %s\n' "$instance" "$port" > "$data/$db/dm.ini"
INIT
chmod +x "$DM_PATH/bin/dminit"
echo "# vendor login environment" >> "$ROOT/dmdba/.bash_profile"
cat > "$DM_PATH/bin/disql" <<'SQL'
#!/bin/sh
sql=$(cat)
case "$sql" in
  *SP_SET_PARA_VALUE*)
    echo "$sql" | grep -q "SP_SET_PARA_VALUE(2, 'ENABLE_LOCAL_OSAUTH', 1)" || exit 1
    touch "$ROOT/osauth-configured" ;;
  *"CONNECT /@"*)
    [ -f "$ROOT/osauth-restarted" ] && [ -f "$ROOT/auth-member" ] || exit 1
    echo "$sql" | grep -q "CONNECT /@localhost:${PORT_NUM:-5236} AS SYSDBA" || exit 1
    [ "$SCENARIO" != osauth_denied ] || exit 0
    echo DM8_OS_AUTH_OK ;;
esac
[ "$SCENARIO" = success ] || [ "$SCENARIO" = osauth_denied ]
SQL
chmod +x "$DM_PATH/bin/disql"
