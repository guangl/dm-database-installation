#!/bin/sh
set -eu
echo vendor-install-detail
cp "$2" "$ROOT/observed.xml"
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
mkdir -p "$data/$db"
printf 'INSTANCE_NAME = %s\nPORT_NUM = %s\n' "$instance" "$port" > "$data/$db/dm.ini"
INIT
chmod +x "$DM_PATH/bin/dminit"
echo dm-environment >> "$ROOT/dmdba/.bash_profile"
cat > "$DM_PATH/bin/disql" <<'SQL'
#!/bin/sh
cat >/dev/null
[ "$SCENARIO" = success ]
SQL
chmod +x "$DM_PATH/bin/disql"
