#!/usr/bin/env bash
# vol.sh — `kata vol`: the agent home volumes, raw ext4 images in $VM_VOLUMES_DIR.
#
#   new NAME [SIZE]   create, format and seed one (default $VM_VOLUME_SIZE, sparse)
#   grow NAME SIZE    make it bigger; the guest grows the fs at the next boot
#   ls                list them, with those a running VM has attached
#   rm NAME           delete one (refused while attached)
#
# The host formats a volume once and never mounts it: everything in it after
# creation was written by the guest (threat: storage-persistence).
set -euo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"
# shellcheck disable=SC1091
source "${HERE}/../config.sh"

usage() {
  echo "usage: kata vol {new NAME [SIZE] | grow NAME SIZE | ls | rm NAME}" >&2
  exit 1
}

vol_file() { echo "${VM_VOLUMES_DIR}/${1}.raw"; }

die() {
  echo "vol: $*" >&2
  exit 1
}

# repo-relative source | path under the home | mode
seed_rows() {
  cat <<EOF
configs/zsh/zshrc|.zshrc|644
configs/npm/npmrc|.npmrc|644
configs/fastfetch/config.jsonc|.config/fastfetch/config.jsonc|644
configs/fastfetch/logo.ans|.config/fastfetch/logo.ans|644
configs/fastfetch/word.txt|.config/fastfetch/word.txt|644
EOF
}

# `install -D` creates missing parents as root; give the agent the whole chain,
# or e.g. ~/.config stays root-owned and the agent gets EACCES in its own home.
chown_chain() {
  local home="$1" dir="$2"
  while [[ "$dir" == "$home"/* ]]; do
    chown "${GUEST_UID}:${GUEST_UID}" "$dir"
    dir="$(dirname "$dir")"
  done
  return 0
}

# Your PUBLIC key, so `kata ssh` skips the guest password. It grants login into
# the sandbox, never anything out of it. Never forward an agent socket (`ssh -A`).
seed_ssh_key() {
  local home="$1" pub="" c hhome
  hhome="$(getent passwd "${HOST_USER}" | cut -d: -f6)"
  [[ -n "$hhome" ]] || return 0
  for c in "${KATA_SSH_KEY_NAME}.pub" id_ed25519.pub id_ecdsa.pub id_rsa.pub; do
    if [[ -r "${hhome}/.ssh/${c}" ]]; then
      pub="${hhome}/.ssh/${c}"
      break
    fi
  done
  if [[ -z "$pub" ]]; then
    say "[!] no ssh public key for ${HOST_USER} — kata ssh will ask for the guest password" >&2
    return 0
  fi
  install -d -o "$GUEST_UID" -g "$GUEST_UID" -m 700 "${home}/.ssh"
  install -o "$GUEST_UID" -g "$GUEST_UID" -m 600 "$pub" "${home}/.ssh/authorized_keys"
  return 0
}

# The dotfiles and your public key, into a fresh dir.
# CLAUDE.md is the image's: guest/image/kata-home.sh links it at boot.
seed_into() {
  local home="$1" src dst mode
  while IFS='|' read -r src dst mode; do
    [[ -f "${REPO_ROOT}/guest/${src}" ]] || die "missing source config: guest/${src}"
    install -D -o "$GUEST_UID" -g "$GUEST_UID" -m "$mode" "${REPO_ROOT}/guest/${src}" "${home}/${dst}"
    chown_chain "$home" "$(dirname "${home}/${dst}")"
  done < <(seed_rows)
  seed_ssh_key "$home"
  return 0
}

as_root() {
  if [[ $EUID -ne 0 ]]; then
    echo "run as root (kata vol wraps this in sudo)" >&2
    exit 1
  fi
  return 0
}

attached() { (use_vm "$1" && session_alive); } # does a running VM hold volume $1?

cmd_new() {
  as_root
  local name="${1:-}" size="${2:-$VM_VOLUME_SIZE}"
  [[ -n "$name" ]] || usage
  valid_name "$name"
  local f
  f="$(vol_file "$name")"
  if [[ -e "$f" ]]; then
    refuse "volume '${name}' already exists" <<EOF
fix: kata vol rm ${name}     (it is deleted for good)
EOF
  fi
  # Files root 600: qemu opens them as root, then writes through that fd as the
  # agent. The directory is 755 so `kata vol ls` needs no sudo.
  install -d -m 755 -o root -g root "$VM_VOLUMES_DIR"

  # mkfs -d fills the filesystem from a directory, so the seed goes in without
  # mounting anything. The staged files are agent-owned, and uids carry over.
  STAGE="$(mktemp -d)" PARTIAL="${f}.tmp" # globals: the trap outlives this function
  trap 'rm -rf "$STAGE"; rm -f "$PARTIAL"' EXIT
  install -d -o "$GUEST_UID" -g "$GUEST_UID" -m 755 "${STAGE}/home"
  seed_into "${STAGE}/home"

  truncate -s "$size" "${f}.tmp"
  chmod 600 "${f}.tmp"
  mkfs.ext4 -q -L "$HOME_LABEL" -d "${STAGE}/home" \
    -E "root_owner=${GUEST_UID}:${GUEST_UID}" "${f}.tmp"
  mv -f "${f}.tmp" "$f"
  PARTIAL=""
  say "[ok] volume ${name}: ${size}, sparse, seeded — use: kata vm --ssh ${name}"
}

cmd_ls() {
  local f name
  if [[ ! -d "$VM_VOLUMES_DIR" ]]; then
    echo "no volumes yet — kata vol new ${VM_VOLUME}"
    return 0
  fi
  printf "  %-20s %8s %8s  %s\n" NAME SIZE USED ""
  shopt -s nullglob
  for f in "$VM_VOLUMES_DIR"/*.raw; do
    name="$(basename "$f" .raw)"
    printf "  %-20s %8s %8s  %s\n" "$name" \
      "$(human_size "$(stat -c %s "$f")")" \
      "$(human_size "$(($(stat -c %b "$f") * 512))")" \
      "$(if attached "$name"; then echo "attached$(use_vm "$name" && tmp_note)"; fi)"
  done
  return 0
}

# The host only changes the file's length, never reads it: the guest's
# x-systemd.growfs fills the new space at the next mount.
cmd_grow() {
  as_root
  local name="${1:-}" size="${2:-}"
  [[ -n "$name" && -n "$size" ]] || usage
  valid_name "$name"
  local f new
  f="$(vol_file "$name")"
  [[ -e "$f" ]] || refuse "no volume '${name}'" <<EOF
fix: kata vol ls
EOF
  if attached "$name"; then
    refuse "volume '${name}' is attached to a running VM" <<EOF
qemu sizes the disk at boot; grow it while it is detached.
fix: kata vm --stop ${name}
EOF
  fi
  new="$(numfmt --from=iec "${size%B}")"
  if ((new <= $(stat -c %s "$f"))); then
    refuse "volume '${name}' is already $(human_size "$(stat -c %s "$f")")" <<EOF
Growing only: shrinking would cut the filesystem off under the guest.
EOF
  fi
  truncate -s "$new" "$f"
  say "[ok] volume ${name} is now $(human_size "$new"); the guest grows its fs at the next boot"
}

cmd_rm() {
  as_root
  local name="${1:-}"
  [[ -n "$name" ]] || usage
  valid_name "$name"
  local f
  f="$(vol_file "$name")"
  [[ -e "$f" ]] || refuse "no volume '${name}'" <<EOF
fix: kata vol ls
EOF
  if attached "$name"; then
    refuse "volume '${name}' is attached to a running VM" <<EOF
fix: kata vm --stop ${name}
EOF
  fi
  rm -f "$f"
  say "[ok] volume ${name} deleted — logins in it stay valid server-side until revoked"
}

sub="${1:-}"
shift || true
case "$sub" in
new) cmd_new "$@" ;;
grow) cmd_grow "$@" ;;
ls) cmd_ls ;;
rm) cmd_rm "$@" ;;
*) usage ;;
esac
