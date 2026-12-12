#!/usr/bin/env bash
# Run from any directory. Each run has its own empty set of line hits.
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
export DM8_COVERAGE_DIR
DM8_COVERAGE_DIR=$(mktemp -d "${TMPDIR:-/tmp}/dm8-coverage.XXXXXXXX")
trap 'rm -rf -- "$DM8_COVERAGE_DIR"' EXIT

bash -n install-dameng-dm8-standalone-linux.sh
zsh -n install-dameng-dm8-standalone-linux.sh
bash -n uninstall-dameng-dm8-standalone-linux.sh
python3 -c 'import tree_sitter, tree_sitter_bash'

ruby tests/test_catalog.rb
node --test --test-reporter=spec --experimental-test-coverage --test-coverage-lines=95 \
  --test-coverage-include=docs/assets/handbook.js tests/handbook.test.cjs | tee "$DM8_COVERAGE_DIR/node.log"
# Node reports 100% for an empty include pattern. Require an actual file row.
grep -Fq 'handbook.js' "$DM8_COVERAGE_DIR/node.log" || { echo '缺少手册脚本覆盖数据' >&2; exit 1; }
ruby tests/test_platform.rb
ruby tests/test_uninstaller.rb
ruby tests/test_installer.rb
python3 tests/shell_coverage.py "$DM8_COVERAGE_DIR"
