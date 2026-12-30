#!/usr/bin/env bash
# tests/vm.sh — boots the real image through the real vm.sh, with no root: a
# private user, network and mount namespace, volumes and state in a temp dir.
# The live bridge, VMs and volumes are not touched. About 30 s.
#
#   T1  `kata vm --tmp` boots, and ssh with your key works
#   T2  its volume is deleted by a clean stop, with everything else
#   T3  ... but kept when qemu is killed
#   T4  --tmp never adopts an existing volume
#   T5  a plain VM's volume survives a clean stop
#   E2  a missing agent_vm table is refused (the rest of E is in guards.sh)
#   D1  `kata down` removes everything, on a host with no `inet filter` table
set -uo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=tests/lib.sh
source "${HERE}/lib.sh"
IN=(unshare --map-root-user --map-auto -n -m --propagation private)
if [[ "${1:-}" != inside ]]; then
  why=""
  img="$(cd "$ROOT" && bash -c 'source ./config.sh; echo "$VM_BASES_DIR/$VM_BASE_NAME"')"
  if [[ $EUID -eq 0 ]]; then why="run it as yourself"; fi
  if ! "${IN[@]}" true 2>/dev/null; then why="needs user namespaces and a range in /etc/subuid"; fi
  if [[ ! -r "${img}.qcow2" ]]; then why="cannot read ${img}.qcow2"; fi
  if [[ ! -w /dev/kvm ]]; then why="no /dev/kvm"; fi
  if [[ -n "$why" ]]; then
    for i in T1 T2 T3 T4 T5 E2 D1; do skip "$i" "a throwaway VM, booted" "$why"; done
    report
    exit $?
  fi
  TMP="$(mktemp -d /tmp/kata-vm-test.XXXXXX)"
  "${IN[@]}" "$0" inside "$TMP" "$img"
  rc=$?
  "${IN[@]}" rm -rf "$TMP" # some files belong to mapped uids
  exit $rc
fi
TMP="$2" IMG="$3"

mkdir -p "$TMP"/{root/.ssh,bases,run}
ssh-keygen -q -t ed25519 -N '' -f "$TMP/root/.ssh/kata"
mount --bind "$TMP/root" /root
mount --bind /dev/null /etc/ssh/ssh_config # ssh refuses one whose owner is unmapped here
ln -s "${IMG}.qcow2" "$TMP/bases/base.qcow2"
cp "${IMG}.json" "$TMP/bases/base.json"
unset SUDO_USER
export HOME=/root USER=root HOST_USER=root VM_IMAGES_DIR="$TMP" VM_BASES_DIR="$TMP/bases" \
  VM_VOLUMES_DIR="$TMP/volumes" VM_RUN_ROOT="$TMP/run" VM_BASE_NAME=base VM_TMP_MEM=2G
# shellcheck source=config.sh
source "${ROOT}/config.sh"

ip link set lo up
ip link add "$BRIDGE" type bridge
ip addr add "${HOST_IP}/${PREFIX}" dev "$BRIDGE"
ip link set "$BRIDGE" up
nft -f "${ROOT}/nft/agent_l2.nft"
nft add table inet agent_vm # vm.sh only looks that it is there
python3 - "$HOST_IP" "$PROXY_PORT" 2>/dev/null <<'PY' &
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self): self.send_response(403); self.end_headers()
http.server.ThreadingHTTPServer((sys.argv[1], int(sys.argv[2])), H).serve_forever()
PY
STUB=$!
trap 'for n in $(vm_names); do "$ROOT/scripts/vm.sh" --stop --force "$n"; done >/dev/null 2>&1; kill $STUB' EXIT
until listens "$HOST_IP" "$PROXY_PORT"; do sleep 0.1; done

vm() { "${ROOT}/scripts/vm.sh" --smp 4 "$@" </dev/null; }
in_vm() { "${ROOT}/scripts/ssh.sh" "$@" </dev/null; }
vol() { if [[ -e "$VM_VOLUMES_DIR/$1.raw" ]]; then echo kept; else echo gone; fi; }
gone() { # wait until VM $1's teardown is over
  for _ in $(seq 100); do [[ -e "$VM_RUN_ROOT/$1.json" ]] || return 0; sleep 0.1; done
  return 1
}

section "throwaway VMs, booted (T)"
"${ROOT}/scripts/vol.sh" new task 2G >/dev/null
vm --tmp >"$TMP/tmp1.out" 2>&1 & B1=$! # side by side: also two VMs in two slots
vm --tmp t2 >"$TMP/t2.out" 2>&1 & B2=$!
vm --ssh --mem 2G task >"$TMP/task.out" 2>&1 & B3=$!
wait "$B1" "$B2" "$B3"
is T1 "--tmp with no name is tmp1, and ssh works" "kata-tmp1 agent" "$(in_vm tmp1 'echo $(hostname) $(id -un)' 2>&1)"
is T1 "--tmp NAME is a throwaway of that name" "kata-t2 true" \
  "$(in_vm t2 hostname 2>&1) $(use_vm t2 && state_field tmp)"
is T1 "three VMs, three addresses" 3 "$(cat "$VM_RUN_ROOT"/*.json | jq -r .ip | sort -u | wc -l)"
says T1 "vol ls says which ones are throwaway" "tmp1 .*throwaway" -- "${ROOT}/scripts/vol.sh" ls

in_vm t2 'echo work >work; sync'
kill -KILL "$(use_vm t2 && state_field pid)"
allow T2 "clean stop of the throwaway" -- "${ROOT}/scripts/vm.sh" --stop tmp1
allow T5 "clean stop of the plain VM" -- "${ROOT}/scripts/vm.sh" --stop task
for n in tmp1 t2 task; do gone "$n"; done
is T2 "a clean stop deletes the throwaway volume" gone "$(vol tmp1)"
is T3 "a killed qemu leaves it" kept "$(vol t2)"
deny T4 "--tmp refuses the name of an existing volume" "already exists" -- vm --tmp task
is T5 "the plain volume is still there" kept "$(vol task)"
is T2 "no overlay, no tap left" "0 0" \
  "$(find "$TMP" -maxdepth 1 -name 'session-*' | wc -l) $(ip -br link | grep -c '^kata-')"

section "the gate, missing and removed (E, D)"
nft delete table inet agent_vm
deny E2 "a missing agent_vm table is refused" "agent_vm is missing" -- vm --ssh task
nft add table inet agent_vm
podman() { :; } # the real one would look at the host's containers
export -f podman
allow D1 "kata down succeeds" -- "${ROOT}/scripts/net-down.sh"
is D1 "no bridge, no table left" "0 0" \
  "$(ip -br link show "$BRIDGE" 2>/dev/null | wc -l) $(nft list tables | wc -l)"
report
rc=$?
if ((rc)) || [[ -n "${VERBOSE:-}" ]]; then tail -n 25 "$TMP"/*.out; fi
exit $rc
