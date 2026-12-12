unit_state() {
  local value

  value=$(systemctl show -p LoadState "$1") || [[ $value == LoadState=not-found ]] || return 1
  [[ $value == LoadState=?* ]] || return 1
  printf '%s' "${value#LoadState=}"
}

unit_belongs_to_install() {
  local name=$1 start
  start=$(systemctl show -p ExecStart "$name") || return 1
  [[ $start == *"{ path=$home/bin/${name%.service} ;"* ]]
}
