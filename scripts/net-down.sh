#!/usr/bin/env bash
# net-down.sh — inverse of net-up.sh (`kata down`). Idempotent. agent_isolate is
# persistent and deliberately survives.
set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"
# shellcheck disable=SC1091
source "${HERE}/../config.sh"

[[ $EUID -eq 0 ]] || {
  echo "run as root (kata down)"
  exit 1
}

LIVE="$(vm_names | paste -sd' ')"
if [[ -n "$LIVE" ]]; then
  gate "$([[ "${1:-}" == --force ]] && echo true || echo false)" "VMs are running: ${LIVE}" <<EOF
They would lose their only way out.
fix: kata vm --stop NAME     (or: kata down --force)
EOF
fi

podman rm -f "$PROXY_NAME" 2>/dev/null >/dev/null || true
echo "[-] mitmproxy stopped"

# Our tagged accepts in the host's persistent input chain. Not every host has that
# chain: without `|| true`, pipefail ends the script here, half torn down.
HANDLES=$(nft --handle list chain inet filter input 2>/dev/null |
  awk '/alt-proxy-vm-ingress/ {for(i=1;i<=NF;i++) if ($i=="handle") print $(i+1)}' || true)
for h in ${HANDLES}; do
  nft delete rule inet filter input handle "$h" 2>/dev/null || true
done
echo "[-] alt-proxy exceptions removed"

nft delete table inet agent_vm 2>/dev/null || true
echo "[-] nft table agent_vm removed"

nft delete table bridge agent_l2 2>/dev/null || true
for tap in /sys/class/net/kata-*; do
  if [[ -e "$tap" ]]; then ip link del "$(basename "$tap")" 2>/dev/null || true; fi
done
if ip link show "$BRIDGE" &>/dev/null; then
  ip link del "$BRIDGE"
  echo "[-] bridge $BRIDGE removed"
fi

say "[ok] net down"
