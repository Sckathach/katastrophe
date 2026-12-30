#!/usr/bin/env bash
# ssh.sh — a shell in a running sandbox (`kata ssh`). Any number at once;
# closing one does nothing to the guest.
#
#   kata ssh [NAME]             interactive shell; offers to boot NAME if it is down
#   kata ssh [NAME] nvidia-smi  run one command (exit code forwarded)
#
# The first word is a VM name when a volume has that name, else a command.
set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"
# shellcheck disable=SC1091
source "${HERE}/../config.sh"

# vm.sh execs this while still root. Re-exec as you, with -H, or ssh would use
# root's ~/.ssh and fall back to the password.
if [[ $EUID -eq 0 && -n "${SUDO_USER:-}" ]]; then
  exec sudo -H -u "$SUDO_USER" -- "$0" "$@"
fi

NAME=""
if [[ "${1:-}" =~ ^[a-z0-9][a-z0-9_-]*$ && -e "${VM_VOLUMES_DIR}/${1}.raw" ]]; then
  NAME="$1"
  shift
fi
NAME="$(pick_vm "$NAME")"
use_vm "$NAME"
if ! session_alive; then
  if [[ $# -eq 0 && -t 0 ]]; then
    say "[*] ${NAME} is not running, booting it"
    exec "${HERE}/../kata" vm --ssh "$NAME"
  fi
  echo "${NAME} is not running — start it with: kata vm --ssh ${NAME}" >&2
  exit 1
fi
VM_IP="$(state_field ip)"

# The guest gets a fresh host key every session (throwaway root), it sits on a
# private bridge only this host reaches, and it is untrusted by construction:
# host-key checking protects nothing here. Password is `agent`; a key seeded by
# `kata vol new` is tried first.
SSH_OPTS=(
  -o UserKnownHostsFile=/dev/null
  -o StrictHostKeyChecking=no
  -o LogLevel=ERROR
)

# A named key is ignored without -i. IdentitiesOnly stops ssh offering every
# other key first and hitting MaxAuthTries. Never add -A.
KATA_SSH_KEY="${HOME}/.ssh/${KATA_SSH_KEY_NAME}"
if [[ -r "$KATA_SSH_KEY" ]]; then
  SSH_OPTS+=(-i "$KATA_SSH_KEY" -o IdentitiesOnly=yes)
fi

# For 11-test-detached-session.sh: prove this script agrees a session is up
# without hanging on a password prompt.
if [[ -n "${KATA_SSH_DRYRUN:-}" ]]; then
  echo "would connect: ssh ${SSH_OPTS[*]} ${GUEST_USER}@${VM_IP} ${*:-}"
  exit 0
fi

if [[ $# -gt 0 ]]; then
  exec ssh "${SSH_OPTS[@]}" "${GUEST_USER}@${VM_IP}" -- "$@"
fi
exec ssh "${SSH_OPTS[@]}" "${GUEST_USER}@${VM_IP}"
