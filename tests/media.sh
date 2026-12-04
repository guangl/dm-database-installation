#!/bin/sh
set -eu
echo vendor-install-detail
cp "$2" "$ROOT/observed.xml"
[ "$SCENARIO" != media_failure ] || exit 21
data=${DM_DATA_DIR:-$DM_PATH/data}
mkdir -p "$data/DAMENG" "$DM_PATH/bin" "$ROOT/javatmp"
echo 'INSTANCE_NAME = DMSERVER' > "$data/DAMENG/dm.ini"
echo dm-environment >> "$ROOT/dmdba/.bash_profile"
cat > "$DM_PATH/bin/disql" <<'SQL'
#!/bin/sh
cat >/dev/null
[ "$SCENARIO" = success ]
SQL
chmod +x "$DM_PATH/bin/disql"
