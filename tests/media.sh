#!/bin/sh
set -eu
echo vendor-install-detail
cp "$2" "$ROOT/observed.xml"
[ "$SCENARIO" != media_failure ] || exit 21
mkdir -p "$DM_PATH/data/DAMENG" "$DM_PATH/bin"
echo ini > "$DM_PATH/data/DAMENG/dm.ini"
cat > "$DM_PATH/bin/disql" <<'SQL'
#!/bin/sh
cat >/dev/null
[ "$SCENARIO" = success ]
SQL
chmod +x "$DM_PATH/bin/disql"
