# 以 dmdba 在同一文件系统解包，成功后再原子替换登录配置。
restore_profile_archive() {
  runuser -u dmdba -- bash -c '
    set -eu
    cd -- "$1"
    tmp=$(mktemp -d .dm8-profile.XXXXXXXX)
    cleanup() { rm -rf -- "$tmp"; }
    trap cleanup EXIT
    tar -C "$tmp" -xpf - .bash_profile
    [[ -f $tmp/.bash_profile && ! -L $tmp/.bash_profile ]]
    mv -fT -- "$tmp/.bash_profile" .bash_profile
  ' bash "$1" < "$record/profile.tar"
}
