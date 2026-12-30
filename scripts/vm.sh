#!/usr/bin/env bash
# vm.sh — the sandbox: a qemu/KVM guest with the agent home on a volume, a NIC
# on the gated bridge, and optionally the dGPU via VFIO. Run `kata up` first.
set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"
# shellcheck disable=SC1091
source "${HERE}/../config.sh"

MEM=""
SMP="$VM_SMP"
INTERNET_ENABLED=true
VOL_NAME=""
SSH_MODE=false
GPU_MODE=false
ACTION=run # run | status | stop
AUTO_UP=false # `kata` passes --up; the guard tests do not
FORCE=false
TMP_MODE=false

usage() {
  cat <<EOF
usage: kata vm [NAME] [options]

qemu/KVM VM. The agent home is a volume ('kata vol') mounted AS the guest's
/home/agent, so ~/.claude, ~/.cache/huggingface and every checkout survive a
session. Egress via mitmproxy on ${BRIDGE}.

  NAME              the home volume to attach (default ${VM_VOLUME}), which is also
                    the VM's name. Several can run at once, one per volume.
                    '--vol NAME' is the same.
  --tmp             a throwaway VM: NAME (default tmp1, tmp2, …) is a new volume
                    (${VM_TMP_VOLUME_SIZE}, ${VM_TMP_MEM} of memory), deleted at poweroff. Push your work
                    first. Kept if qemu dies any other way. Implies --ssh.
  --gpu             hand the physical GPU to the guest via VFIO. One VM
                    at a time. Needs 'kata gpu-mode sandbox' and a reboot first.
  --ssh             boot headless in the BACKGROUND and ssh into it.
                    The guest outlives the shell: reconnect with 'kata ssh NAME' from
                    any number of terminals; stop with 'poweroff' inside or
                    'kata vm --stop NAME'. Not compatible with --no-int.
  --no-int          no network attached
  --mem SIZE        guest memory (default ${VM_MEM})
  --smp N           guest vCPUs (default ${VM_SMP})
  --force           override a launch guard (CA drift). Each one
                    says what it protects you from; none protects you from the
                    guest.

  --status          show the running VMs (no root needed)
  --stop            ACPI-poweroff it
  --stop --force    SIGTERM qemu instead. Not clean: no fs sync.

Every session boots the one image 'kata build-base' makes
(${VM_BASES_DIR}/${VM_BASE_NAME}.qcow2) on a throwaway overlay: system changes
die at poweroff, only the home persists.

--gpu needs a reboot to switch sides: systemd-logind holds a DRM fd on the card,
so the only way to free it is to never create the DRM node ('kata gpu-mode').
EOF
  exit 1
}

while [[ $# -gt 0 ]]; do
  case $1 in
  --vol)
    VOL_NAME="$2"
    shift 2
    ;;
  --up)
    AUTO_UP=true
    shift
    ;;
  --tmp)
    TMP_MODE=true
    SSH_MODE=true
    shift
    ;;
  --status)
    ACTION=status
    shift
    ;;
  --stop)
    ACTION=stop
    shift
    ;;
  --force)
    FORCE=true
    shift
    ;;
  --no-int)
    INTERNET_ENABLED=false
    shift
    ;;
  --mem)
    MEM="$2"
    shift 2
    ;;
  --smp)
    SMP="$2"
    shift 2
    ;;
  --ssh)
    SSH_MODE=true
    shift
    ;;
  --gpu)
    GPU_MODE=true
    shift
    ;;
  -h | --help) usage ;;
  -*)
    echo "unknown arg: $1"
    usage
    ;;
  *)
    VOL_NAME="$1"
    shift
    ;;
  esac
done

# --- Session registry ------------------------------------------------------
# One $VM_STATE_FILE per VM answers "is it running, and what is it" for --status,
# --stop and `kata ssh`. use_vm selects one, state_field reads it (lib.sh).

# Only called when the pid is confirmed dead, and only as root (it is in /run).
clear_stale_session() {
  local rd
  rd="$(state_field rundir)"
  [[ $EUID -eq 0 ]] || return 0
  rm -f "$VM_STATE_FILE"
  [[ -n "$rd" && "$rd" == "${VM_RUN_ROOT}/"* ]] && rm -rf "$rd"
  return 0
}

cmd_status() {
  local name names="$VOL_NAME"
  if [[ -z "$names" ]]; then names="$(vm_names)"; fi
  if [[ -z "$names" ]]; then echo "no VM running"; fi
  for name in $names; do
    valid_name "$name"
    use_vm "$name"
    status_one "$name"
  done
  return 0
}

status_one() {
  if ! session_alive; then
    if [[ -e "$VM_STATE_FILE" ]]; then
      echo "$1: not running (stale state file from a killed session)"
      clear_stale_session
    else
      echo "$1: not running"
    fi
    return 0
  fi
  # From the state file, not this invocation's flags: believe the session.
  local pid base gpu vol mem smp sess
  pid="$(state_field pid)"
  base="$(state_field base)"
  gpu="$(state_field gpu)"
  vol="$(state_field vol)"
  mem="$(state_field mem)"
  smp="$(state_field smp)"
  sess="$(state_field session)"
  cat <<EOF
$1 running at $(state_field ip) (${sess}, qemu pid ${pid})
    base=${base}  gpu=${gpu}  mem=${mem}  smp=${smp}
    vol=${vol} → /home/${GUEST_USER}$(tmp_note)
    serial log → $(state_field rundir)/serial.log

  connect:  kata ssh $1
  stop:     kata vm --stop $1     (or 'poweroff' inside the guest)
EOF
  return 0
}

cmd_stop() {
  [[ $EUID -eq 0 ]] || {
    echo "run as root (kata vm --stop wraps this in sudo)"
    exit 1
  }
  local name
  name="$(pick_vm "$VOL_NAME")"
  use_vm "$name"
  session_alive || {
    echo "${name} is not running"
    if [[ -e "$VM_STATE_FILE" ]]; then clear_stale_session; fi
    exit 0
  }
  local pid rd
  pid="$(state_field pid)"
  rd="$(state_field rundir)"

  # An attached session has no monitor socket (stdio holds it) and its recorded
  # pid is this script, not qemu: signalling it is not a clean shutdown.
  if [[ "$(state_field attached)" == true && "$FORCE" != true ]]; then
    echo "that session is attached to a serial console (started without --ssh)."
    echo "  stop it there: type 'poweroff' in the guest, or Ctrl-A x"
    echo "  or force it:   kata vm --stop --force   (no fs sync)"
    exit 1
  fi

  if [[ "$FORCE" == true ]]; then
    say "[!] forced stop of qemu (pid ${pid}) — NOT a clean shutdown, the guest filesystem is not synced"
    kill -TERM "$pid" 2>/dev/null || true
    for _ in 1 2 3 4 5; do
      pid_alive "$pid" || break
      sleep 1
    done
    if pid_alive "$pid"; then
      say "[!] still alive after SIGTERM — SIGKILL"
      kill -KILL "$pid" 2>/dev/null || true
    fi
  else
    # ACPI power button: a normal guest poweroff, so the fs syncs.
    local sock="${rd}/monitor.sock"
    [[ -S "$sock" ]] || {
      echo "no monitor socket at ${sock} (session started before --stop existed?)"
      echo "  stop it from inside: kata ssh, then poweroff"
      echo "  or force it:         kata vm --stop --force"
      exit 1
    }
    say "[*] ACPI poweroff → qemu monitor ..."
    qemu_monitor_send "$sock" system_powerdown || {
      say "[!] could not talk to the monitor socket (need socat or python3)"
      exit 1
    }
  fi

  local i
  for i in $(seq 1 90); do
    pid_alive "$pid" || {
      say "[ok] ${name} stopped"
      return 0
    }
    sleep 1
  done
  say "[!] still running after 90s. The guest may be hung."
  echo "    force it: kata vm --stop --force"
  exit 1
}

case "$ACTION" in
status)
  cmd_status
  exit 0
  ;;
stop)
  cmd_stop
  exit 0
  ;;
esac

if [[ "$TMP_MODE" == true && -z "$VOL_NAME" ]]; then
  n=1
  while [[ -e "${VM_VOLUMES_DIR}/tmp${n}.raw" || -e "${VM_RUN_ROOT}/tmp${n}.json" ]]; do n=$((n + 1)); done
  VOL_NAME="tmp${n}"
fi
[[ -n "$VOL_NAME" ]] || VOL_NAME="$VM_VOLUME"
if [[ -z "$MEM" ]]; then
  if [[ "$TMP_MODE" == true ]]; then MEM="$VM_TMP_MEM"; else MEM="$VM_MEM"; fi
fi
valid_name "$VOL_NAME"
use_vm "$VOL_NAME"
if session_alive; then
  refuse "${VOL_NAME} is already running" <<EOF
fix: kata ssh ${VOL_NAME}     (or: kata vm --stop ${VOL_NAME})
EOF
fi
if [[ "$GPU_MODE" == true ]]; then
  for other in $(vm_names); do
    if [[ "$(use_vm "$other" && state_field gpu)" == true ]]; then
      refuse "${other} has the GPU" <<EOF
A passed-through card belongs to one VM.
fix: kata vm --stop ${other}
EOF
    fi
  done
fi
VOL_FILE="${VM_VOLUMES_DIR}/${VOL_NAME}.raw"
if [[ "$TMP_MODE" == true ]]; then
  # Never adopt an existing volume: it would be deleted at poweroff.
  if [[ -e "$VOL_FILE" ]]; then
    refuse "volume '${VOL_NAME}' already exists, --tmp only makes new ones" <<EOF
fix: kata vm --ssh ${VOL_NAME}     (use it as it is, and keep it)
     kata vol rm ${VOL_NAME}       (delete it)
EOF
  fi
elif [[ ! -f "$VOL_FILE" ]]; then
  refuse "no home volume '${VOL_NAME}'" <<EOF
fix: kata vol new ${VOL_NAME}
EOF
fi
[[ $EUID -eq 0 ]] || {
  echo "run as root (sudo)"
  exit 1
}

if [[ "$SSH_MODE" == true ]]; then
  [[ "$INTERNET_ENABLED" == true ]] || {
    echo "--ssh needs the bridge NIC — not compatible with --no-int"
    exit 1
  }
  command -v ssh >/dev/null || {
    echo "--ssh needs an ssh client (install openssh)"
    exit 1
  }
  command -v setsid >/dev/null || {
    echo "--ssh needs setsid (util-linux) to detach the session"
    exit 1
  }
fi

# --- The image -------------------------------------------------------------
# Never agent-writable: it is parsed as root (threat: base-poisoning).
require_storage "$VM_BASES_DIR"
BACKING="$(base_img "$VM_BASE_NAME")"
if [[ ! -f "$BACKING" ]]; then
  refuse "no guest image at ${BACKING}" <<EOF
fix: kata build-base
EOF
fi

command -v qemu-system-x86_64 >/dev/null || {
  echo "install qemu (qemu-full / qemu-system-x86 / qemu-kvm)"
  exit 1
}
command -v qemu-img >/dev/null || {
  echo "install qemu-img (qemu-utils on Debian)"
  exit 1
}

# --- Image sanity: CA drift ------------------------------------------------
# The image and the host are each fine; the PAIR is wrong. Empty on either side
# is unknown, never a mismatch.
if [[ "$INTERNET_ENABLED" == true ]]; then
  BASE_CA="$(base_ca "$VM_BASE_NAME")"
  HOST_CA="$(ca_fingerprint)"
  if [[ -n "$BASE_CA" && -n "$HOST_CA" && "$BASE_CA" != "$HOST_CA" ]]; then
    gate "$FORCE" "image '${VM_BASE_NAME}' trusts a different mitmproxy CA than the one running" <<EOF
base: ${BASE_CA}   host: ${HOST_CA}

net-up.sh regenerates the CA whenever ${PROXY_CA_PEM} is missing, and the
image's trust store is baked in at build time. Every TLS request in the guest
would fail certificate validation — a symptom that names the proxy rather than
the image.

fix: kata build-base          (rebuild against the current CA)
     kata vm --force …        (boot anyway; expect TLS errors)
EOF
  fi
fi

# --- Egress preflight ------------------------------------------------------
# Only what is missing: a restarted proxy cuts the other VMs' connections.
if [[ "$AUTO_UP" == true && "$INTERNET_ENABLED" == true ]] &&
  { ! ip link show "$BRIDGE" || ! nft list table inet agent_vm || ! nft list table bridge agent_l2 ||
    [[ "$(proxy_state)" == down ]]; } &>/dev/null; then
  "${HERE}/net-up.sh"
fi

# Three checks, none subsumes another: the bridge (the NIC's link), agent_vm
# (the gate the guest's packets are matched in), and proxy_state (something
# ANSWERS — structure checks were all green while the proxy hung). proxy_state
# comes from the host, so it cannot replace the nft check.
if [[ "$INTERNET_ENABLED" == true ]]; then
  ip link show "$BRIDGE" &>/dev/null || refuse "bridge ${BRIDGE} is missing" <<EOF
The guest's only NIC has nothing to attach to.
fix: kata up
EOF

  nft list table inet agent_vm &>/dev/null || refuse "nft table inet agent_vm is missing" <<EOF
That table IS the session gate: the guest's packets arrive over ${BRIDGE} and
are matched there. Without it they hit the terminal drop and nothing works.
fix: kata up
EOF

  nft list table bridge agent_l2 &>/dev/null || refuse "nft table bridge agent_l2 is missing" <<EOF
It ties each VM to its address; without it one VM could pose as another.
fix: kata up
EOF

  PSTATE="$(proxy_state)"
  case "$PSTATE" in
  ok) : ;;
  down) refuse "nothing is listening on ${HOST_IP}:${PROXY_PORT}" <<EOF
The guest's only route out is down. Every request in the session would hang.
fix: kata up
EOF
    ;;
  wedged) refuse "mitmproxy on ${HOST_IP}:${PROXY_PORT} accepts connections but does not answer" <<EOF
This reads as a broken allowlist and is not one (docs/egress.md, IPv6).
fix: kata down && kata up
EOF
    ;;
  # Not 403 = not our addon. Booting against it would mean unfiltered egress
  # with every structural check green.
  *) refuse "the proxy on ${HOST_IP}:${PROXY_PORT} answered ${PSTATE}, expected 403" <<EOF
Something is listening there, but it did not deny an unresolvable host — so it
is not the allowlist addon, and the sandbox would have UNFILTERED egress.
fix: kata down && kata up   (then: podman logs agent-proxy)
EOF
    ;;
  esac
fi

# --- GPU passthrough (VFIO) -----------------------------------------------
# VFIO opens groups, not devices: every device in the GPU's IOMMU group must be
# on vfio-pci and passed together. gpu-mode.sh binds at boot; here we verify.
VFIO_ARGS=()
if [[ "$GPU_MODE" == true ]]; then
  GPU_ADDR="$(gpu_addr)"
  [[ -n "$GPU_ADDR" ]] || {
    echo "--gpu: no NVIDIA GPU found (set GPU_PCI_ADDR to override autodetection)"
    exit 1
  }
  mapfile -t GPU_GROUP < <(gpu_group_devices "$GPU_ADDR") || {
    echo "--gpu: could not read the IOMMU group for $GPU_ADDR (is the IOMMU on?)"
    exit 1
  }
  for d in "${GPU_GROUP[@]}"; do
    drv="$(pci_driver "$d")"
    if [[ "$drv" != "vfio-pci" ]]; then
      echo "--gpu: $d is bound to '${drv:-<none>}', not vfio-pci."
      echo
      echo "  The whole IOMMU group has to be on vfio-pci before the guest can"
      echo "  take any of it. Switch the host over and reboot:"
      echo "      kata gpu-mode sandbox && sudo reboot"
      echo "  Check the current state any time with: kata gpu-mode status"
      exit 1
    fi
    # romfile= (empty) is REQUIRED with -vga none: the GPU becomes the only VGA
    # device, SeaBIOS tries to execute its (incomplete, laptop) option ROM and
    # hangs. Symptom: live qemu, zero-byte serial.log (docs/gpu.md).
    # GPU_ROMFILE applies to the display function only, never the audio one.
    rom="romfile="
    if [[ -n "${GPU_ROMFILE:-}" && "$d" == "$GPU_ADDR" ]]; then
      [[ -r "$GPU_ROMFILE" ]] || {
        echo "--gpu: GPU_ROMFILE not readable: $GPU_ROMFILE"
        exit 1
      }
      rom="romfile=${GPU_ROMFILE}"
    fi
    VFIO_ARGS+=(-device "vfio-pci,host=${d},${rom}")
  done
  say "[+] GPU passthrough: ${GPU_GROUP[*]}"
fi

SESSION="session-$$-$(date +%s)"
OVERLAY="${VM_IMAGES_DIR}/${SESSION}.qcow2"
RUN_DIR="${VM_RUN_ROOT}/${SESSION}"
mkdir -p "$VM_IMAGES_DIR" "$RUN_DIR"
VM_SLOT="" VM_TAP="" VM_IP=""

TMP_VOL="" # the volume to delete at the end; set only once we have made it
QEMU_PID=""
HANDED_OFF=0 # 1 once vm-supervise.sh owns the session

cleanup() {
  set +e
  # Detached: the supervisor owns teardown. Running it here would pull the
  # overlay out from under a healthy guest.
  [[ $HANDED_OFF -eq 1 ]] && return 0
  if [[ -n "$QEMU_PID" ]] && pid_alive "$QEMU_PID"; then
    kill "$QEMU_PID" 2>/dev/null
    wait "$QEMU_PID" 2>/dev/null
  fi
  wait 2>/dev/null
  rm -f "$VM_STATE_FILE"
  rm -rf "$RUN_DIR"
  rm -f "$OVERLAY"
  if [[ -n "$TMP_VOL" ]]; then rm -f "$TMP_VOL"; fi # never booted, so empty
  if [[ -n "$VM_SLOT" ]]; then
    ip link del "$VM_TAP" 2>/dev/null
    l2_forget "$VM_SLOT"
  fi
}
trap cleanup EXIT
# HUP too: bash killed by an untrapped signal skips its EXIT trap, and a closed
# terminal would leave the state file, rundir and overlay behind.
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# World-readable, paths only. A state file with no live pid counts as a leftover,
# so `pid` is filled in once qemu runs. Best-effort: no jq costs --status only.
write_state() { # $1 = pid to watch ("" = none yet), $2 = attached? (true|false)
  command -v jq >/dev/null || return 0
  mkdir -p "$VM_RUN_ROOT"
  jq -n \
    --arg base "$VM_BASE_NAME" \
    --arg backing "$BACKING" \
    --arg overlay "$OVERLAY" \
    --arg mem "$MEM" \
    --arg vol "$VOL_NAME" \
    --arg ip "$VM_IP" \
    --argjson slot "$VM_SLOT" \
    --arg session "$SESSION" \
    --arg rundir "$RUN_DIR" \
    --arg pid "${1:-}" \
    --argjson attached "${2:-false}" \
    --argjson smp "$SMP" \
    --argjson internet "$INTERNET_ENABLED" \
    --argjson gpu "$GPU_MODE" \
    --argjson tmp "$TMP_MODE" \
    '{base: $base, backing: $backing, overlay: $overlay, mem: $mem,
          smp: $smp, internet: $internet, gpu: $gpu, vol: $vol, tmp: $tmp,
          ip: $ip, slot: $slot,
          session: $session, rundir: $rundir,
          attached: $attached,
          pid: (if $pid == "" then null else ($pid|tonumber) end)}' \
    >"$VM_STATE_FILE" 2>/dev/null || true
  chmod 0644 "$VM_STATE_FILE" 2>/dev/null || true
  return 0
}

# The slot is reserved by the state file, so both happen under one lock: two
# `kata vm` at once would otherwise take the same address.
command -v jq >/dev/null || refuse "jq is missing" <<<"fix: install jq"
exec 9>"${VM_RUN_ROOT}/.lock"
flock 9
VM_SLOT="$(free_slot "$VOL_NAME")" || refuse "no free VM slot" <<EOF
$(vm_names | paste -sd' ') running; '${VM_VOLUME}' has a slot of its own.
fix: kata vm --stop NAME     (or a wider VM_SLOT_LAST, then kata build-base)
EOF
VM_TAP="$(vm_tap "$VM_SLOT")"
VM_IP="$(vm_ip "$VM_SLOT")"
write_state "" false
exec 9>&-

if [[ "$TMP_MODE" == true ]]; then
  "${HERE}/vol.sh" new "$VOL_NAME" "$VM_TMP_VOLUME_SIZE" >/dev/null
  TMP_VOL="$VOL_FILE"
fi

# Same size as build-base grew the base to, or partition table and disk disagree.
qemu-img create -F qcow2 -b "$BACKING" -f qcow2 "$OVERLAY" "$VM_DISK_SIZE" >/dev/null

# --- Network --------------------------------------------------------------
# A tap on the bridge, never SLIRP (threat: no-slirp). Created here, not by
# qemu-bridge-helper: spawn=deny forbids qemu to fork it, and the helper is a
# setuid binary any local user can drive. No `user` owner on purpose: qemu opens
# it as root before the drop, and an agent-owned tap would let any agent-uid
# process (an escaped qemu) attach and inject frames on the bridge.
NET_ARGS=(-nic none)
if [[ "$INTERNET_ENABLED" == true ]]; then
  ip link del "$VM_TAP" 2>/dev/null || true # left by a crashed session
  ip tuntap add dev "$VM_TAP" mode tap
  # isolated: this port talks to the host only, never to another VM's. Set
  # before `up`, with agent_l2, so there is no moment without them.
  ip link set "$VM_TAP" master "$BRIDGE"
  ip link set "$VM_TAP" type bridge_slave isolated on
  l2_allow "$VM_SLOT"
  ip link set "$VM_TAP" up
  NET_ARGS=(
    -netdev "tap,id=n0,ifname=${VM_TAP},script=no,downscript=no"
    -device "virtio-net-pci,netdev=n0,mac=$(vm_mac "$VM_SLOT"),romfile="
  )
fi

# threat: qemu-uid-drop. Every privileged resource (/dev/kvm, the tap, the
# disks) is opened during init as root; then qemu drops to
# the kata uid, so an escape lands where agent_isolate already fences it. This
# script stays root for cleanup. Needs qemu >= 8.0; refuses to run qemu as root
# unless ALLOW_QEMU_ROOT=1.
RUNAS_ARGS=()
id -u "$KATA_USER" >/dev/null 2>&1 || {
  echo "host user '$KATA_USER' missing — needed to drop qemu privileges"
  exit 1
}
if qemu-system-x86_64 -help 2>/dev/null | grep -q 'run-with'; then
  RUNAS_ARGS=(-run-with "user=${KATA_USER}")
elif [[ "${ALLOW_QEMU_ROOT:-}" == 1 ]]; then
  say "[!] qemu lacks '-run-with user=' — running qemu AS ROOT (ALLOW_QEMU_ROOT=1); an escape would land as root"
else
  echo "qemu lacks '-run-with user=' (need >= 8.0). Refusing to run qemu as root."
  echo "  upgrade qemu, or re-run with ALLOW_QEMU_ROOT=1 to override (escape would land as root)."
  exit 1
fi


echo "VM | mem=${MEM} smp=${SMP} internet=${INTERNET_ENABLED} gpu=${GPU_MODE}"
say "    vol=${VOL_NAME} (${VOL_FILE}) → /home/${GUEST_USER}"
say "    image=$(base_describe "$VM_BASE_NAME")"
say "         ${BACKING}"
say "    overlay=${OVERLAY}  (throwaway, ${VM_DISK_SIZE} max, on host /)"
[[ "$INTERNET_ENABLED" == true && "$SSH_MODE" != true ]] && echo "    tip: for nvim/TUIs, re-run with --ssh (this serial console is poor for them)"

# VFIO pins all guest RAM and charges it to RLIMIT_MEMLOCK. At init qemu is root
# (CAP_IPC_LOCK, limit ignored, but locked_vm is still charged); after the uid
# drop, the next DMA map — SeaBIOS shadowing 0xc0000 — is checked against the
# inherited limit (8M) and fails: "vfio: DMA mapping failed", qemu aborts.
# Bounded at RAM + 1G, not unlimited, so an escaped qemu cannot pin the host.
if [[ "$GPU_MODE" == true ]]; then
  ulimit -l $(($(mem_kib "$MEM") + 1048576))
fi

# prealloc with --gpu moves page faults to boot.
MEM_OBJ="memory-backend-memfd,id=mem,size=${MEM}"
[[ "$GPU_MODE" == true ]] && MEM_OBJ="${MEM_OBJ},prealloc=on"

# threat: qemu-device-surface. `-display none` removes the display BACKEND, not
# the stdvga DEVICE — `-vga none` removes the device (a VGA bug in
# docs/vm-escape-2026-08.md). The machine options live in config.sh.
QEMU_MACHINE="q35,accel=kvm,${QEMU_MACHINE_OPTS}"

QEMU_BASE=(
  qemu-system-x86_64
  -nodefaults
  -machine "$QEMU_MACHINE"
  -vga none
  -cpu host
  -m "$MEM" -smp "$SMP"
  -drive "file=${OVERLAY},if=none,id=hd0,format=qcow2"
  -device virtio-blk-pci,drive=hd0,bootindex=1
  # format=raw, never probed: a probe would let the guest's bytes pick qcow2
  # and a backing file on the host. discard: fstrim in the guest frees space.
  -drive "file=${VOL_FILE},if=none,id=home,format=raw,discard=unmap"
  -device virtio-blk-pci,drive=home
  -object "$MEM_OBJ"
  -numa node,memdev=mem
  # The guest takes it as hostname (guest/image/kata-home.sh).
  -smbios "type=1,serial=${VOL_NAME}"
  "${NET_ARGS[@]}"
  "${VFIO_ARGS[@]}"
  "${RUNAS_ARGS[@]}"
)
if [[ "$QEMU_SANDBOX_OPTS" != off ]]; then QEMU_BASE+=(-sandbox "$QEMU_SANDBOX_OPTS"); fi

QEMU_RC=0
if [[ "$SSH_MODE" == true ]]; then
  # --- Detached session -----------------------------------------------------
  # The guest outlives this command: vm-supervise.sh, under setsid, owns qemu and
  # the teardown. Otherwise closing this terminal would SIGHUP the guest.
  SERIAL_LOG="${RUN_DIR}/serial.log"
  # Outside RUN_DIR: teardown deletes that, and this log is the evidence of a failed boot.
  SUP_LOG="${VM_RUN_ROOT}/last-${VOL_NAME}.log"
  : >"$SUP_LOG"
  QEMU_BASE+=(
    -display none
    -serial "file:${SERIAL_LOG}"
    # For `kata vm --stop`: the ACPI button without the guest's password.
    -monitor "unix:${RUN_DIR}/monitor.sock,server=on,wait=off"
  )

  # `declare -p` hands the argv over losslessly; the rundir is root-owned.
  {
    echo "# generated by vm.sh — consumed by vm-supervise.sh"
    printf 'SESSION=%q\n' "$SESSION"
    printf 'RUN_DIR=%q\n' "$RUN_DIR"
    printf 'OVERLAY=%q\n' "$OVERLAY"
    printf 'GPU_MODE=%q\n' "$GPU_MODE"
    printf 'MEM=%q\n' "$MEM"
    printf 'VM_STATE_FILE=%q\n' "$VM_STATE_FILE"
    printf 'VM_SLOT=%q\n' "$VM_SLOT"
    printf 'VM_TAP=%q\n' "$VM_TAP"
    printf 'TMP_VOL=%q\n' "$TMP_VOL"
    declare -p QEMU_BASE
  } >"${RUN_DIR}/session.env"

  say "    serial log → ${SERIAL_LOG}"
  say "[*] booting headless, waiting for ssh on ${VM_IP}:22 ..."
  had_state=false # write_state skips silently without jq
  if [[ -e "$VM_STATE_FILE" ]]; then had_state=true; fi
  setsid "${HERE}/vm-supervise.sh" "$RUN_DIR" </dev/null >>"$SUP_LOG" 2>&1 &
  HANDED_OFF=1

  ssh_ready=0
  for _ in $(seq 1 180); do
    if (exec 3<>"/dev/tcp/${VM_IP}/22") 2>/dev/null; then
      ssh_ready=1
      break
    fi
    # The supervisor removes the state file when qemu is gone.
    if [[ "$had_state" == true && ! -e "$VM_STATE_FILE" ]]; then
      say "[!] the session exited during boot:"
      tail -20 "$SUP_LOG" | sed 's/^/    /'
      exit 1
    fi
    sleep 1
  done
  [[ $ssh_ready -eq 1 ]] || {
    say "[!] ssh never came up on ${VM_IP}:22"
    echo "    serial:     ${SERIAL_LOG}"
    echo "    supervisor: ${SUP_LOG}"
    echo "    the guest is still running — kata vm --status / --stop"
    exit 1
  }

  say "[ok] session up; it keeps running when you exit the shell — reconnect: kata ssh ${VOL_NAME} (as many terminals as you like), stop: poweroff inside or kata vm --stop ${VOL_NAME}$(tmp_note)"
  exec "${HERE}/ssh.sh" "$VOL_NAME"
fi

# --- Attached session (serial console) -------------------------------------
# qemu owns the terminal, so there is no `$!`: the recorded pid is this script,
# alive exactly as long as the session. Hence --stop refuses to signal it.
write_state "$$" true
"${QEMU_BASE[@]}" -nographic -serial mon:stdio || QEMU_RC=$?
if [[ $QEMU_RC -ne 0 ]]; then say "[!] qemu exited ${QEMU_RC}"; fi
