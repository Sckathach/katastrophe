# config.sh — every constant, in one place. Declarations only: the functions
# live in scripts/lib.sh, sourced below, so scripts `source ../config.sh` and
# never touch lib.sh directly.
#
# Every value is `${VAR:-default}`: an exported variable or config.local.sh
# (gitignored) overrides it.

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"
# shellcheck disable=SC1091
source "${REPO_ROOT}/scripts/lib.sh"

# Sourced FIRST, so everything derived below is derived from your values. Its
# own lines must use the `:-` form too, or they silently beat the environment
# (tests/unit.sh C1). if-block, not `&& source`: that fails `set -e` when absent.
if [[ -f "${REPO_ROOT}/config.local.sh" ]]; then
  # shellcheck disable=SC1091
  source "${REPO_ROOT}/config.local.sh"
fi

# The host user qemu drops to and agent_isolate's skuid drop keys on, so an
# escape lands somewhere already fenced. The guest's agent takes the same uid,
# which is also the owner `kata vol new` stages the seed as.
AGENT_UID="${AGENT_UID:-1001}"
AGENT_USER="${AGENT_USER:-agent}"

# The guest takes VM_IP statically; there is no DHCP server on the bridge.
BRIDGE="${BRIDGE:-virbr-agent}"
HOST_IP="${HOST_IP:-10.201.0.1}"
VM_IP="${VM_IP:-10.201.0.10}"
# The guest NIC, created by vm.sh (≤15 chars). One session at a time, one tap.
VM_TAP="${VM_TAP:-tap-agent}"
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
UPSTREAM_API_KEYS="${UPSTREAM_API_KEYS:-ANTHROPIC_API_KEY OPENAI_API_KEY GEMINI_API_KEY OPENROUTER_API_KEY}"

# Root-owned 0600 KEY=value file, parsed (never sourced) by net-up.sh. Not your
# shell: sudo's env_reset strips exported keys.
UPSTREAM_KEYS_FILE="${UPSTREAM_KEYS_FILE:-${PROXY_ETC_DIR}/upstream-keys}"

# A basename under ~/.ssh, not a path: ssh.sh resolves it as you, vol.sh as
# root, each against the right home. Named keys need `-i`, which ssh.sh passes.
# Generate with:  ssh-keygen -t ed25519 -f ~/.ssh/kata -C kata
KATA_SSH_KEY_NAME="${KATA_SSH_KEY_NAME:-kata}"

# git daemon, as you, serving the bare repos under SHARED_SRC_DIR (git-serve.sh).
GIT_PORT="${GIT_PORT:-9418}"
GIT_RUN_DIR="${GIT_RUN_DIR:-${XDG_RUNTIME_DIR:-/tmp}/katastrophe}"
GIT_DAEMON_PID="${GIT_DAEMON_PID:-${GIT_RUN_DIR}/git-daemon.pid}"
GIT_MAX_INPUT="${GIT_MAX_INPUT:-268435456}" # 256M cap on one agent push

# Ports the sandbox may reach on HOST_IP — the only source for the nft accepts
# net-up.sh inserts. Must stay after the individual port vars.
SANDBOX_HOST_PORTS="${SANDBOX_HOST_PORTS:-$PROXY_PORT $GIT_PORT}"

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

# The session registry: world-readable, paths and scalars only.
VM_STATE_FILE="${VM_STATE_FILE:-${VM_RUN_ROOT}/current.json}"

# --- GPU passthrough (VFIO) -----------------------------------------------
# Empty = autodetect the first NVIDIA VGA/3D device.
GPU_PCI_ADDR="${GPU_PCI_ADDR:-}"
# Drop-ins, never edits to mkinitcpio.conf: a botched edit is an unbootable host.
VFIO_MODPROBE_CONF="${VFIO_MODPROBE_CONF:-/etc/modprobe.d/kata-vfio.conf}"
VFIO_MKINITCPIO_CONF="${VFIO_MKINITCPIO_CONF:-/etc/mkinitcpio.conf.d/kata-vfio.conf}"
# Only if the guest driver will not initialise the card (docs/gpu.md).
GPU_ROMFILE="${GPU_ROMFILE:-}"

# --- Storage --------------------------------------------------------------
# The ownership classes ARE the security model:
#   root, written by qemu as the agent  VM_VOLUMES_DIR      the guest's /home/agent
#   you rw / agent ro (git daemon)      SHARED_STORAGE_DIR  git interchange
#   you rw / agent none                 VM_BASES_DIR        threat: base-poisoning
# Bridged only by the `kata project` git interchange, never a shared-writable path.
SHARED_STORAGE_DIR="${SHARED_STORAGE_DIR:-/var/lib/agent-shared}"
SHARED_SRC_DIR="${SHARED_SRC_DIR:-${SHARED_STORAGE_DIR}/src}"

# You, even under sudo: owner of the you-side trees.
HOST_USER="${HOST_USER:-${SUDO_USER:-${USER:-}}}"

