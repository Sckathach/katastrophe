#!/usr/bin/env bash
# GUEST, every boot (kata-home.service): point the home volume at what the image
# ships, so a rebuild reaches volumes that already exist.
#   kata-home.sh name    as root: take the VM's name as hostname
#   kata-home.sh         as the guest user: the links
set -euo pipefail
K=/opt/kata

if [[ "${1:-}" == name ]]; then
  f=/sys/class/dmi/id/product_serial # vm.sh: -smbios type=1,serial=NAME
  [[ -r $f ]] || exit 0
  name="$(tr -cd 'a-z0-9-' <"$f")"
  [[ -n "$name" ]] || exit 0
  # Without the hosts line every sudo complains that it cannot resolve the host.
  grep -q " kata-${name}\$" /etc/hosts || echo "127.0.1.1 kata-${name}" >>/etc/hosts
  hostname "kata-${name}"
  exit 0
fi

link() { # link TARGET LINK: never replaces a real file or directory
  mkdir -p "$(dirname "$2")"
  if [[ -e "$2" && ! -L "$2" ]]; then
    echo "kept $2: it is a real file, so the image's $1 is not used"
    return 0
  fi
  ln -sfn "$1" "$2"
}
link $K/CLAUDE.md ~/.claude/CLAUDE.md
