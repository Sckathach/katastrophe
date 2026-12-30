#!/usr/bin/env bash
# tests/unit.sh — the pure functions in scripts/lib.sh. No root, no VM, no
# network; runs in under a second, so there is no excuse not to run it.
#
# Invariants covered:
#   B3  a missing sidecar is never fatal
#   B4  an unknown CA is "unknown", never "mismatch"
#   B5  an image past VM_BASE_MAX_AGE_DAYS says a rebuild is due
#   W1  a storage root with the wrong owner is refused
#   P1  state_field renders a present-and-false field as false, not as empty
#   P2  vm.sh's write_state produces valid JSON (its failure is silenced)
#   C1  an environment override beats ~/.config/kata/config.sh (the contract every
#       per-run override and half of guards.sh depends on)
#   Q1  the stripped qemu machine options are all still there
#   Q2  both guest-booting scripts consume them, with -nodefaults -vga none
#   Q4  the session path does not link libslirp
#   V2  the home volume is attached as format=raw, never probed
#   M1  one slot, hence one address, per running VM; the default volume keeps its own
set -uo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=tests/lib.sh
source "${HERE}/lib.sh"

# Run a snippet with lib.sh + config.sh loaded, in a subshell so an `exit 1`
# inside a guard is the snippet's exit status and not this script's.
kata_sh() { bash -c "cd '${ROOT}' && source ./config.sh && $1"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

section "image metadata (B)"

# B3: a base with an image but no sidecar must still describe and still boot.
: >"${TMP}/orphan.qcow2"
allow B3 "a base with no sidecar is still usable" -- \
  kata_sh "VM_BASES_DIR='${TMP}'; d=\"\$(base_describe orphan)\"; [[ \"\$d\" == *unversioned* ]]"

# B4: the guard must not fire when either side is unknown — otherwise every
# base that predates the ca field becomes unbootable. This is the same rule as
# `kata status` saying "unknown (needs sudo)" instead of printing a red row.
allow B4 "an absent CA fingerprint reads as unknown, not as a mismatch" -- \
  kata_sh "VM_BASES_DIR='${TMP}'; [[ -z \"\$(base_ca orphan)\" ]]"

# B5: the age nag is computed from the sidecar's date, so backdate one.
: >"${TMP}/img.qcow2"
kata_sh "VM_BASES_DIR='${TMP}'; base_meta_write img" >/dev/null
allow B5 "a fresh image does not ask for a rebuild (positive control)" -- \
  kata_sh "VM_BASES_DIR='${TMP}'; [[ \"\$(base_describe img)\" != *'rebuild due'* ]]"
jq '.created = "2020-01-01T00:00:00Z"' "${TMP}/img.json" >"${TMP}/old.json"
mv "${TMP}/old.json" "${TMP}/img.json"
allow B5 "an old image says a rebuild is due" -- \
  kata_sh "VM_BASES_DIR='${TMP}'; [[ \"\$(base_describe img)\" == *'rebuild due'* ]]"

section "storage + foot-gun guards (W)"

# W1: the failure this prevents is data loss, not a permission error. A
# mountpoint with nothing mounted on it is an ordinary root-owned directory, so
# a ROOT write succeeds onto the root filesystem and vanishes under the next
# mount. Ownership is the invariant; `mountpoint -q` was only a proxy for it.
mkdir -p "${TMP}/notours"
deny W1 "a storage root with the wrong owner is refused" "owned by|expected" -- \
  kata_sh "VM_BASES_DIR='${TMP}/notours'; HOST_USER=kata-nobody; require_storage \"\$VM_BASES_DIR\""

allow W1 "a path that is not a storage root demands nothing (positive control)" -- \
  kata_sh "require_storage '${TMP}/notours'"

section "state-file reader (P)"

# P1: jq's `//` fires on false as well as null, so `.gpu // empty` turned a
# present-and-false field into the empty string — a CPU session reporting `gpu=`,
# i.e. "cannot tell" when it means "no".
cat >"${TMP}/state.json" <<'JSON'
{"session":"s1","gpu":false,"mem":"32G","to":null}
JSON
is P1 "a false field renders as false" "false" \
  "$(kata_sh "VM_STATE_FILE='${TMP}/state.json'; state_field gpu")"
is P1 "a null field renders as empty" "" \
  "$(kata_sh "VM_STATE_FILE='${TMP}/state.json'; state_field to")"
is P1 "a string field survives" "32G" \
  "$(kata_sh "VM_STATE_FILE='${TMP}/state.json'; state_field mem")"

# P2: write_state's jq failure is silenced on purpose (no jq costs --status
# only), so a template naming a variable it no longer passes yields NO state
# file, and every session runs invisible to status, --stop and kata ssh.
sed -n '/^write_state() {/,/^}/p' "${ROOT}/scripts/vm.sh" >"${TMP}/write_state.sh"
is P2 "write_state produces valid JSON" "123" \
  "$(bash -c "set -euo pipefail; VM_RUN_ROOT='${TMP}/run' VM_STATE_FILE='${TMP}/ws.json'
     VM_BASE_NAME=b BACKING=b OVERLAY=o MEM=1G VOL_NAME=v VM_IP=i VM_SLOT=11 SESSION=s RUN_DIR=r SMP=1
     INTERNET_ENABLED=true GPU_MODE=false TMP_MODE=false; source '${TMP}/write_state.sh'
     write_state 123 false; jq -r .pid '${TMP}/ws.json'" 2>&1)"

# M1: the slot decides a VM's address, and the address is its identity.
mkdir -p "${TMP}/slots"
slot() { kata_sh "VM_RUN_ROOT='${TMP}/slots'; free_slot $1 || echo full"; }
is M1 "the default volume gets the first slot" 10 "$(slot main)"
is M1 "another VM never gets it" 11 "$(slot task)"
echo '{"slot":11,"pid":null}' >"${TMP}/slots/booting.json"
echo "{\"slot\":12,\"pid\":$$}" >"${TMP}/slots/live.json"
echo '{"slot":13,"pid":4194303}' >"${TMP}/slots/dead.json"
is M1 "booting and live slots are taken, a dead one is free" 13 "$(slot task)"
is M1 "the running VMs are listed" live "$(kata_sh "VM_RUN_ROOT='${TMP}/slots'; vm_names")"
is M1 "no slot left is an error, not a duplicate" full "$(kata_sh "VM_SLOT_LAST=12; VM_RUN_ROOT='${TMP}/slots'; free_slot task || echo full")"
deny M1 "a name that is a path is refused" "bad name" -- kata_sh "pick_vm ../x"

section "config loading (C)"

# C1 exists because breaking it is INVISIBLE, and it silently disabled a security
# test for a day. ~/.config/kata/config.sh is sourced FIRST and every line in it must be
# `VAR="${VAR:-value}"`; a bare `VM_VOLUMES_DIR=/mnt/key` still works for normal
# use, so nothing complains — but from then on `env VM_VOLUMES_DIR=... kata` is
# ignored, which is what README documents as the way to override and what
# guards.sh needs to point vm.sh at its temp volume. (It once silently disabled
# a guard test for a day.)
#
# Whatever ~/.config/kata/config.sh holds locally, the contract is the same: the
# environment wins. Checked on the values a test would actually override.
for v in VM_VOLUMES_DIR VM_BASES_DIR PROXY_PORT ALLOWLIST_PROFILE QEMU_MACHINE_OPTS; do
  is C1 "an env override of ${v} beats ~/.config/kata/config.sh" "kata-probe" \
    "$(env "${v}=kata-probe" bash -c "cd '${ROOT}' && source ./config.sh && printf '%s' \"\${${v}}\"")"
done

section "emulated device surface (Q)"

# threat: qemu-device-surface. Every emulated device is guest-reachable attack
# surface, and two of these flags exist because of named bugs in
# docs/vm-escape-2026-08.md. They are one-word deletions that leave a
# perfectly working guest behind, which is exactly why they need a test: nothing
# else in the system notices if they go, and the regression is silent until
# someone else finds the bug for you.
#
# Text assertions rather than a live qtree, deliberately — this suite is the
# unprivileged one and must not need a VM. The live check is tests/MANUAL.md Q0.
OPTS="$(bash -c "cd '${ROOT}' && source ./config.sh && printf '%s' \"\$QEMU_MACHINE_OPTS\"")"

# Q1: the option list itself. In config.sh rather than in each script, because
# vm.sh and build-base.sh both boot a guest and two copies would drift.
for opt in vmport=off hpet=off smbus=off sata=off usb=off i8042=off graphics=off smm=off; do
  case "$OPTS" in
  *"$opt"*) _pass Q1 "QEMU_MACHINE_OPTS carries ${opt}" ;;
  *) _fail Q1 "QEMU_MACHINE_OPTS carries ${opt}" "got: ${OPTS}" ;;
  esac
done

# Q2/Q3: BOTH guest-booting scripts consume it, and both strip the defaults.
# -display none removes the display BACKEND; the stdvga DEVICE stays on the bus
# without -nodefaults -vga none. That device is the one his fourth QEMU bug was
# in, and it was present in every session this project had ever run.
for f in vm.sh build-base.sh; do
  src="$(cat "${ROOT}/scripts/${f}")"
  for needle in '-nodefaults' '-vga none' 'QEMU_MACHINE_OPTS'; do
    case "$src" in
    *"$needle"*) _pass Q2 "scripts/${f} passes ${needle}" ;;
    *) _fail Q2 "scripts/${f} passes ${needle}" "not found in scripts/${f}" ;;
    esac
  done
done

# Q4: the escape we do not have (threat: no-slirp). -netdev user needs no bridge,
# no root and no qemu-bridge-helper, so it is the tempting fix for any networking
# problem -- and it links libslirp, which is a published escape chain. Scoped to
# the SESSION path: build-base.sh does use SLIRP, unprivileged and by necessity,
# which is stated in threat-model.md rather than hidden behind a passing test.
case "$(cat "${ROOT}/scripts/vm.sh")" in
*"-netdev user"* | *"netdev=user"*) _fail Q4 "no SLIRP in the session path" "vm.sh mentions -netdev user; see threat: no-slirp" ;;
*) _pass Q4 "no SLIRP in the session path (the guest is on a tap)" ;;
esac

# V2: a probed format is chosen by the image's first bytes, which the guest
# writes: a qcow2 header naming a host file as its backing file, read by qemu.
case "$(grep -F 'file=${VOL_FILE}' "${ROOT}/scripts/vm.sh")" in
*format=raw*) _pass V2 "the home volume is attached as format=raw" ;;
*) _fail V2 "the home volume is attached as format=raw" "no format=raw on the VOL_FILE drive in scripts/vm.sh" ;;
esac

report
