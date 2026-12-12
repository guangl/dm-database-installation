remove_unit() {
  local name=$1 state_after

  systemctl daemon-reload || return 1
  state_after=$(unit_state "$name") || return 1
  [[ $state_after != not-found ]] || return 0
  [[ $state_after == loaded ]] && unit_belongs_to_install "$name" || return 1
  systemctl stop "$name" || return 1
  unit_belongs_to_install "$name" || return 1
  bash "$home/script/root/dm_service_uninstaller.sh" -n "${name%.service}" </dev/null || return 1
  systemctl daemon-reload || return 1
  [[ $(unit_state "$name") == not-found ]]
}

cleanup_temporary_files() {
  local failed=0

  if [[ -n $media_dir ]]; then
    if (( mount_attempted )) && mountpoint -q -- "$media_dir/iso"; then
      umount -- "$media_dir/iso" || {
        echo "卸载失败，保留挂载目录：$media_dir/iso" >&2
        failed=1
      }
    fi
    if (( ! failed )); then
      rm -rf --one-file-system -- "$media_dir" || failed=1
    fi
  fi
  if [[ -n $config ]]; then
    rm -f -- "$config" || failed=1
  fi
  return "$failed"
}
