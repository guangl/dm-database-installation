#!/usr/bin/env bash
set -euo pipefail
dest=${1:?specify an output directory}
mkdir -p "$dest"
for arch in amd64 arm64 loong64; do
  CGO_ENABLED=0 GOOS=linux GOARCH=$arch go build -trimpath -buildvcs=false \
    -ldflags='-s -w -buildid=' -o "$dest/$arch" scripts/dmzip.go
  digest=$(openssl dgst -sha256 < "$dest/$arch")
  digest=${digest##* }
  mv "$dest/$arch" "$dest/$digest"
  printf '%s %s\n' "$arch" "$digest"
done
