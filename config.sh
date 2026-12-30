# config.sh — every constant, in one place. Declarations only: the functions
# live in scripts/lib.sh, sourced below, so scripts `source ../config.sh` and
# never touch lib.sh directly.
#
# Every value is `${VAR:-default}`: an exported variable or
# ~/.config/kata/config.sh overrides it.

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"
# shellcheck disable=SC1091
source "${REPO_ROOT}/scripts/lib.sh"

# You, even under sudo: owner of the you-side trees and of the config below.
HOST_USER="${HOST_USER:-${SUDO_USER:-${USER:-}}}"

# Yours, outside this repo so that it survives without it:
#   config.sh   overrides of this file     env   KEY=value tokens, 0600
# Through getent, not $HOME: under sudo that is root's.
KATA_CONFIG_DIR="${KATA_CONFIG_DIR:-$(getent passwd "${HOST_USER:-root}" | cut -d: -f6 || true)/.config/kata}"

# Sourced FIRST, so everything derived below is derived from your values. Its
# own lines must use the `:-` form too, or they silently beat the environment
# (tests/unit.sh C1). if-block, not `&& source`: that fails `set -e` when absent.
if [[ -f "${KATA_CONFIG_DIR}/config.sh" ]]; then
  # shellcheck disable=SC1091
  source "${KATA_CONFIG_DIR}/config.sh"
fi

# HOST account qemu drops to; agent_isolate drops everything this uid sends, so
# an escape lands fenced. Nothing else may run as it.
KATA_UID="${KATA_UID:-1001}"
KATA_USER="${KATA_USER:-kata}"

# GUEST account, and the owner of every file on a home volume: changing the uid
# orphans existing volumes. Not the host's `agent` user, which has another uid.
GUEST_UID="${GUEST_UID:-1001}"
GUEST_USER="${GUEST_USER:-agent}"

# No DHCP server on the bridge. A VM gets a slot n, hence the address
# ${HOST_IP%.*}.n, the MAC VM_MAC_PREFIX:n and the tap kata-n; the image knows
# every MAC in the range, so changing these three needs a rebuild.
VM_SLOT_FIRST="${VM_SLOT_FIRST:-10}"
VM_SLOT_LAST="${VM_SLOT_LAST:-25}"
VM_MAC_PREFIX="${VM_MAC_PREFIX:-52:54:00:6b:61}"
BRIDGE="${BRIDGE:-virbr-agent}"
HOST_IP="${HOST_IP:-10.201.0.1}"
PREFIX="${PREFIX:-24}"

# --- Host services the sandbox talks to -----------------------------------

# mitmproxy: the TLS-terminating egress gate. The CA is per-deployment; its
# public cert is baked into the guest image by build-base.sh.
PROXY_PORT="${PROXY_PORT:-8080}"
PROXY_NAME="${PROXY_NAME:-agent-proxy}"
PROXY_IMAGE="${PROXY_IMAGE:-docker.io/mitmproxy/mitmproxy:latest}"
PROXY_ETC_DIR="${PROXY_ETC_DIR:-/etc/agent-proxy}"
PROXY_CA_DIR="${PROXY_CA_DIR:-${PROXY_ETC_DIR}/mitmproxy}"
PROXY_CA_PEM="${PROXY_CA_PEM:-${PROXY_CA_DIR}/mitmproxy-ca.pem}"
PROXY_CA_CERT="${PROXY_CA_CERT:-${PROXY_CA_DIR}/mitmproxy-ca-cert.pem}"
# World-readable copy of the public cert, so host-side readers need no root.
PROXY_CA_CERT_PUB="${PROXY_CA_CERT_PUB:-${PROXY_ETC_DIR}/mitmproxy-ca-cert.pem}"

# swe | research | local, defined in proxy/mitmproxy/allowlist.py. An unknown
# name refuses to start the proxy. `kata status` reads the DEPLOYED profile out
# of the gate, which differs from this until you re-run `kata up`.
ALLOWLIST_PROFILE="${ALLOWLIST_PROFILE:-research}"

# The guest sends KEY_SENTINEL as its credential and the addon swaps in the real
# key upstream: the agent can spend a key it can never read. The swap fires ONLY
# on this exact string, so OAuth tokens to the same hosts pass untouched — read
# addon.py's header before changing anything here.
KEY_SENTINEL="${KEY_SENTINEL:-sk-kata}"

# Adding a provider is three edits: a name here, UPSTREAM_KEYS in addon.py, and
# an allowlist.py entry (the allowlist runs first).
UPSTREAM_API_KEYS="${UPSTREAM_API_KEYS:-ANTHROPIC_API_KEY OPENAI_API_KEY GEMINI_API_KEY OPENROUTER_API_KEY GITHUB_TOKEN}"

# KEY=value, 0600, yours: parsed, never sourced, by net-up.sh, which is root.
# Not your shell: sudo strips exported keys (docs/sudo-and-env.md).
UPSTREAM_KEYS_FILE="${UPSTREAM_KEYS_FILE:-${KATA_CONFIG_DIR}/env}"

# A basename under ~/.ssh, not a path: ssh.sh resolves it as you, vol.sh as
# root, each against the right home. Named keys need `-i`, which ssh.sh passes.
# Generate with:  ssh-keygen -t ed25519 -f ~/.ssh/kata -C kata
KATA_SSH_KEY_NAME="${KATA_SSH_KEY_NAME:-kata}"

# Ports the sandbox may reach on HOST_IP — the only source for the nft accepts
# net-up.sh inserts. To add a host service, append its port.
SANDBOX_HOST_PORTS="${SANDBOX_HOST_PORTS:-$PROXY_PORT}"

# --- Guest image (Ubuntu 24.04 cloud image, built by build-base.sh) -------
# With UBUNTU_IMAGE_SHA256 set the download is pinned; without it, it is checked
# against the published SHA256SUMS (trust-on-first-use, and labelled so).
UBUNTU_RELEASE="${UBUNTU_RELEASE:-noble}"
UBUNTU_IMAGE_NAME="${UBUNTU_IMAGE_NAME:-ubuntu-24.04-server-cloudimg-amd64.img}"
UBUNTU_IMAGE_BASE="${UBUNTU_IMAGE_BASE:-https://cloud-images.ubuntu.com/releases/${UBUNTU_RELEASE}/release}"
UBUNTU_IMAGE_URL="${UBUNTU_IMAGE_URL:-${UBUNTU_IMAGE_BASE}/${UBUNTU_IMAGE_NAME}}"
UBUNTU_IMAGE_SUMS="${UBUNTU_IMAGE_SUMS:-${UBUNTU_IMAGE_BASE}/SHA256SUMS}"
UBUNTU_IMAGE_SHA256="${UBUNTU_IMAGE_SHA256:-}"
# Not in 24.04's archive; the guest takes the upstream .deb.
FASTFETCH_VER="${FASTFETCH_VER:-2.51.0}"

# --- VM (qemu/KVM) --------------------------------------------------------
# One image: $VM_BASES_DIR/$VM_BASE_NAME.qcow2 + .json (version, date, CA),
# built by `kata build-base` from config alone. Never agent-writable: vm.sh
# parses it as root (threat: base-poisoning). Rebuilt every few days.
VM_BASE_NAME="${VM_BASE_NAME:-base}"
VM_BASE_MAX_AGE_DAYS="${VM_BASE_MAX_AGE_DAYS:-6}"
VM_IMAGES_DIR="${VM_IMAGES_DIR:-/var/lib/agent-vm}"
VM_BASES_DIR="${VM_BASES_DIR:-${VM_IMAGES_DIR}/bases}"
VM_RUN_ROOT="${VM_RUN_ROOT:-/run/agent-vm}"

# The agent home: one raw ext4 image per line of work, attached with virtio-blk
# and mounted by label at /home/agent. The host never mounts it. Raw because
# qemu opens disks as root and raw has no metadata to poison; `format=raw` is
# explicit in vm.sh because a probed format is chosen by the guest's bytes.
VM_VOLUMES_DIR="${VM_VOLUMES_DIR:-${VM_IMAGES_DIR}/volumes}"
VM_VOLUME="${VM_VOLUME:-main}" # what `kata vm` attaches without --vol
VM_VOLUME_SIZE="${VM_VOLUME_SIZE:-400G}" # sparse: costs only what is written
HOME_LABEL="${HOME_LABEL:-agent-home}"
# `kata vm --tmp`: smaller, because several run next to the main one.
VM_TMP_VOLUME_SIZE="${VM_TMP_VOLUME_SIZE:-50G}"
VM_TMP_MEM="${VM_TMP_MEM:-8G}"

# threat: qemu-device-surface. 26 device types without these, 14 with (qtree).
# Shared by vm.sh and build-base.sh so the two cannot drift. smm=off is the one
# most likely to break a boot after a qemu upgrade — bisect from it.
QEMU_MACHINE_OPTS="${QEMU_MACHINE_OPTS:-vmport=off,hpet=off,smbus=off,sata=off,usb=off,i8042=off,graphics=off,smm=off}"

# qemu's own syscall filter: no exec, no obsolete syscalls from an escaped qemu.
# No `elevateprivileges`: deny kills the `-run-with` setuid (the filter is
# installed first), and children fails to set no_new_privs on this qemu. Nothing
# lost: after the drop qemu has no capabilities, and spawn=deny blocks exec of a
# setuid binary — keep spawn=deny for that reason. `off` disables.
QEMU_SANDBOX_OPTS="${QEMU_SANDBOX_OPTS:-on,obsolete=deny,spawn=deny,resourcecontrol=deny}"

# Per-run override: `kata vm --mem/--smp`. With --gpu all of VM_MEM is pinned
# and committed at boot, not lazily used.
VM_MEM="${VM_MEM:-32G}"
VM_SMP="${VM_SMP:-10}"

# The guest ROOT disk. build-base.sh grows the image to this and every session
# overlay is created at it, so the two must agree. It is a throwaway overlay on
# host / — data belongs on the home volume, so growing this buys nothing.
VM_DISK_SIZE="${VM_DISK_SIZE:-40G}"

# --- GPU passthrough (VFIO) -----------------------------------------------
# Empty = autodetect the first NVIDIA VGA/3D device.
GPU_PCI_ADDR="${GPU_PCI_ADDR:-}"
# Drop-ins, never edits to mkinitcpio.conf: a botched edit is an unbootable host.
VFIO_MODPROBE_CONF="${VFIO_MODPROBE_CONF:-/etc/modprobe.d/kata-vfio.conf}"
VFIO_MKINITCPIO_CONF="${VFIO_MKINITCPIO_CONF:-/etc/mkinitcpio.conf.d/kata-vfio.conf}"
# Only if the guest driver will not initialise the card (docs/gpu.md).
GPU_ROMFILE="${GPU_ROMFILE:-}"
