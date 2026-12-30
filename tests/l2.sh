#!/usr/bin/env bash
# tests/l2.sh — VMs cannot pose as, or reach, each other. No root and no VM: the
# real nft/agent_l2.nft on a real bridge, in a private network namespace. Each
# VM is a veth pair: `kata-N` on the bridge, as vm.sh sets it up, and `gN`, the
# guest's end, where raw frames go in as guest root could send them.
#
#   L1  a VM's own frames reach the host (positive control)
#   L2  frames with another VM's address, or another MAC, do not
#   L3  no frame reaches another VM
set -uo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=tests/lib.sh
source "${HERE}/lib.sh"
if [[ "${1:-}" != inside ]]; then
  if ! unshare -rn true 2>/dev/null; then
    skip L1 "one address per VM" "no unprivileged user namespaces here"
    report
    exit $?
  fi
  exec unshare -rn "$0" inside
fi
# shellcheck source=config.sh
source "${ROOT}/config.sh"

# frame IP|ARP FROM_IF SRC_MAC SRC_IP TO_IF -> arrived | lost
frame() {
  python3 - "$@" <<'PY'
import os, socket, struct, sys, time
kind, src_if, mac, ip, dst_if = sys.argv[1:]
m, a, tag = bytes.fromhex(mac.replace(":", "")), socket.inet_aton(ip), os.urandom(12)
bcast = b"\xff" * 6
if kind == "ARP":
    body = struct.pack("!HHBBH", 1, 0x800, 6, 4, 1) + m + a + bytes(6) + bytes([10, 201, 0, 1]) + tag
else:
    body = struct.pack("!BBHHHBBH", 0x45, 0, 20 + len(tag), 0, 0, 64, 17, 0) + a + b"\xff" * 4 + tag
rx = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(3))
rx.bind((dst_if, 0))
rx.settimeout(0.1)
tx = socket.socket(socket.AF_PACKET, socket.SOCK_RAW)
tx.bind((src_if, 0))
tx.send(bcast + m + struct.pack("!H", 0x806 if kind == "ARP" else 0x800) + body)
end = time.monotonic() + 0.5
while time.monotonic() < end:
    try:
        if tag in rx.recv(2048):
            sys.exit(print("arrived"))
    except TimeoutError:
        pass
print("lost")
PY
}

ip link set lo up
ip link add "$BRIDGE" type bridge
ip addr add "${HOST_IP}/${PREFIX}" dev "$BRIDGE"
ip link set "$BRIDGE" up
nft -f "${ROOT}/nft/agent_l2.nft"
for n in 11 12; do
  tap="$(vm_tap "$n")"
  ip link add "$tap" type veth peer name "g$n"
  ip link set "$tap" master "$BRIDGE"
  ip link set "$tap" type bridge_slave isolated on
  l2_allow "$n"
  ip link set "$tap" up
  ip link set "g$n" up
done
for _ in $(seq 1 50); do # a port forwards only once its link is up
  if [[ "$(bridge link show | grep -c 'state forwarding')" == 2 ]]; then break; fi
  sleep 0.1
done

M11="$(vm_mac 11)" M12="$(vm_mac 12)" IP11="$(vm_ip 11)" IP12="$(vm_ip 12)"
section "one address per VM (L)"
for k in IP ARP; do
  is L1 "${k}: VM 11 reaches the host as itself" arrived "$(frame $k g11 "$M11" "$IP11" "$BRIDGE")"
  is L1 "${k}: VM 12 reaches the host as itself" arrived "$(frame $k g12 "$M12" "$IP12" "$BRIDGE")"
  is L2 "${k}: VM 11 with VM 12's address is dropped" lost "$(frame $k g11 "$M11" "$IP12" "$BRIDGE")"
  is L2 "${k}: VM 11 with VM 12's MAC and address is dropped" lost "$(frame $k g11 "$M12" "$IP12" "$BRIDGE")"
  is L2 "${k}: VM 11 with an unknown MAC is dropped" lost "$(frame $k g11 52:54:00:00:00:99 "$IP11" "$BRIDGE")"
  is L3 "${k}: VM 11 does not reach VM 12" lost "$(frame $k g11 "$M11" "$IP11" g12)"
done

l2_forget 12
is L2 "a VM that was stopped is cut off" lost "$(frame IP g12 "$M12" "$IP12" "$BRIDGE")"

# Controls: each denial above is due to the mechanism we think it is.
nft delete table bridge agent_l2
is L2 "without agent_l2 the spoofed frame arrives (control)" arrived "$(frame IP g11 "$M11" "$IP12" "$BRIDGE")"
is L3 "without agent_l2, isolation alone still separates VMs" lost "$(frame IP g11 "$M11" "$IP11" g12)"
ip link set "$(vm_tap 11)" type bridge_slave isolated off
is L3 "without isolation the frame arrives (control)" arrived "$(frame IP g11 "$M11" "$IP11" g12)"
report
