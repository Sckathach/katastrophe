# lib.sh — shared functions. Sourced by config.sh; never source it directly.
#
# STYLE RULE: never end a function or a top-level loop with a bare
# `[[ … ]] && …`. When the test is false the construct returns non-zero, and
# under `set -e` that kills the caller at `source config.sh`, silently. Use an
# if-block or an explicit `return 0`.

# --- Report output ----------------------------------------------------------
# For the report commands (status, bases, doctor). Colour only on a terminal.
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  _C_OK=$'\033[32m' _C_WARN=$'\033[33m' _C_ERR=$'\033[31m' _C_INFO=$'\033[36m' _C_OFF=$'\033[0m'
else
  _C_OK="" _C_WARN="" _C_ERR="" _C_INFO="" _C_OFF=""
fi
ok() { printf '%s[ok]%s %s\n' "$_C_OK" "$_C_OFF" "$*"; }
warn() { printf '%s[--]%s %s\n' "$_C_WARN" "$_C_OFF" "$*"; }
err() { printf '%s[!!]%s %s\n' "$_C_ERR" "$_C_OFF" "$*"; }
info() { printf '%s[..]%s %s\n' "$_C_INFO" "$_C_OFF" "$*"; }

# say "[ok] text": a progress line, its tag coloured. No tag: a detail, dimmed.
# Tests -t on its own stdout, so `say … >&2` looks at stderr.
say() {
  local tag="" c
  if [[ ! -t 1 || -n "${NO_COLOR:-}" ]]; then
    printf '%s\n' "$*"
    return 0
  fi
  if [[ "$*" =~ ^\[(ok|[*+=!])\] ]]; then tag="${BASH_REMATCH[0]}"; fi
  case "$tag" in
  "[ok]" | "[+]") c=32 ;;
  "[!]") c=33 ;;
  "[*]") c=36 ;;
  *) c=2 ;;
  esac
  if [[ -z "$tag" || "$tag" == "[=]" ]]; then tag="$*"; fi # nothing new: all dim
  printf '\033[%sm%s\033[0m%s\n' "$c" "$tag" "${*#"$tag"}"
}

# LC_ALL=C: a French locale prints 3.1G as "3,1G".
human_size() { LC_ALL=C numfmt --to=iec --format='%.1f' "${1:-0}" 2>/dev/null || echo "?"; }

# --- Refusals -------------------------------------------------------------
# One shape for every guard, on stderr:
#
#   error: <one greppable line>
#     <indented detail, from the heredoc on stdin>
#     fix: <the command>
#
# gate() also handles --force, so a guard is one call site, not two bodies that
# drift. The `-t 0` test matters: a caller that forgets the heredoc would
# otherwise block reading the terminal, which looks exactly like a qemu hang.
gate() { # gate <forced: true|false> <summary>   [body on stdin]
  local forced="${1:-false}" summary="$2"
  if [[ "$forced" == true ]]; then
    printf 'warning: %s\n' "$summary" >&2
    if [[ ! -t 0 ]]; then sed 's/^/  /' >&2; fi
    printf '  --force given: proceeding anyway.\n' >&2
    return 0
  fi
  printf 'error: %s\n' "$summary" >&2
  if [[ ! -t 0 ]]; then sed 's/^/  /' >&2; fi
  exit 1
}

refuse() { gate false "$1"; } # the common case: no override exists

# --- Storage readiness ----------------------------------------------------
# Expected owner of a storage root — the ownership CLASS from the security
# model. Empty = don't care. $HOST_USER is empty outside sudo.
_storage_root_owner() {
  case "$1" in
  "$VM_BASES_DIR") echo "${HOST_USER:-}" ;;
  *) echo "" ;;
  esac
}

# Refuse a storage tree that is not ready. The data-loss case: an unmounted
# mountpoint is an ordinary root-owned directory, and a ROOT write there
# succeeds on the root filesystem, then vanishes under the next mount.
#
# The test is ownership, not `mountpoint -q`: it needs no knowledge of the
# medium, and it asserts the invariant itself.
#
# Args: paths about to be used; only the roots they fall under are checked.
# No args = every root.
require_storage() {
  local roots=("$VM_BASES_DIR")
  local paths=("$@") p root bad=()
  ((${#paths[@]})) || paths=("${roots[@]}")
  for p in "${paths[@]}"; do
    [[ -n "$p" ]] || continue
    for root in "${roots[@]}"; do
      [[ -n "$root" ]] || continue
      case "$p" in
      "$root" | "$root"/*) bad+=("$(_storage_root_check "$root")") ;;
      esac
    done
  done

  local uniq
  uniq="$(printf '%s\n' "${bad[@]}" | grep -v '^$' | sort -u || true)"
  [[ -n "$uniq" ]] || return 0

  cat >&2 <<EOF
storage: refusing to continue.

${uniq}

It is yours and never the agent's: the image is parsed as root
(threat: base-poisoning).

fix: sudo install -d -m 700 -o ${HOST_USER:-\$USER} ${VM_BASES_DIR}
EOF
  exit 1
}

# One diagnostic line for a root, or empty when it is fine.
_storage_root_check() {
  local root="$1" want owner
  if [[ ! -d "$root" ]]; then
    echo "  ${root} — does not exist"
    return 0
  fi
  want="$(_storage_root_owner "$root")"
  [[ -n "$want" ]] || return 0
  owner="$(stat -c %U "$root" 2>/dev/null || echo '?')"
  if [[ "$owner" != "$want" ]]; then
    echo "  ${root} — owned by '${owner}', expected '${want}'$(mountpoint -q "$root" || echo ' (nothing mounted here)')"
  fi
  return 0
}

# --- Process liveness ------------------------------------------------------
# Never `kill -0` by its exit status: qemu runs as the kata uid, so kill(2) from
# your uid is EPERM and a live session reads as dead, while root disagrees. It cannot see pid reuse; callers pair it with the
# session's rundir.
pid_alive() {
  local p="${1:-}"
  [[ "$p" =~ ^[0-9]+$ ]] || return 1
  if [[ -d "/proc/${p}" ]]; then return 0; fi
  # With hidepid, /proc has no entry for another user's process: here EPERM is
  # the proof that it exists.
  [[ "$(LC_ALL=C kill -0 "$p" 2>&1 || true)" == *"not permitted"* ]]
}

# --- Session state file ----------------------------------------------------
# One VM per home volume, named after it: $VM_RUN_ROOT/NAME.json, world-readable,
# paths and scalars only. use_vm selects the one everything below reads.
use_vm() { VM_STATE_FILE="${VM_RUN_ROOT}/${1}.json"; }

valid_name() {
  if [[ ! "$1" =~ ^[a-z0-9][a-z0-9_-]{0,31}$ ]]; then
    refuse "bad name '$1'" <<EOF
lowercase letters, digits, - and _, at most 32, not starting with - or _
EOF
  fi
  return 0
}

vm_names() { # every running VM, one per line
  local f
  for f in "$VM_RUN_ROOT"/*.json; do
    if [[ -e "$f" ]] && (VM_STATE_FILE="$f" && session_alive); then basename "$f" .json; fi
  done
  return 0
}

# The VM a command means: the name given, else the only one running, else the
# default volume's.
pick_vm() {
  local name="${1:-}" live
  if [[ -z "$name" ]]; then
    live="$(vm_names)"
    if [[ -z "$live" ]] || grep -qxF -- "$VM_VOLUME" <<<"$live"; then
      name="$VM_VOLUME"
    elif [[ "$live" == *$'\n'* ]]; then
      refuse "several VMs are running, name one" <<<"$live"
    else
      name="$live"
    fi
  fi
  valid_name "$name"
  echo "$name"
}

# --- Slots ------------------------------------------------------------------
vm_ip() { echo "${HOST_IP%.*}.${1}"; }
vm_mac() { printf '%s:%02x\n' "$VM_MAC_PREFIX" "$1"; }
vm_tap() { echo "kata-${1}"; }

# The default volume always gets the first slot, so ~/.ssh/config can name its
# address. A state file with no pid is a VM still booting: its slot is taken.
free_slot() { # $1 = VM name; call under the $VM_RUN_ROOT/.lock flock
  local n f taken=" "
  for f in "$VM_RUN_ROOT"/*.json; do
    [[ -e "$f" ]] || continue
    if [[ -z "$(VM_STATE_FILE="$f" && state_field pid)" ]] || (VM_STATE_FILE="$f" && session_alive); then
      taken+="$(VM_STATE_FILE="$f" && state_field slot) "
    fi
  done
  for ((n = VM_SLOT_FIRST; n <= VM_SLOT_LAST; n++)); do
    if [[ "$1" == "$VM_VOLUME" && $n -gt $VM_SLOT_FIRST ]]; then break; fi
    if [[ "$1" != "$VM_VOLUME" && $n -eq $VM_SLOT_FIRST ]]; then continue; fi
    if [[ "$taken" != *" $n "* ]]; then
      echo "$n"
      return 0
    fi
  done
  return 1
}

# The agent_l2 element of a slot: this tap may only send as this MAC and address.
l2_element() { echo "{ \"$(vm_tap "$1")\" . $(vm_mac "$1") . $(vm_ip "$1") }"; }
l2_allow() { nft add element bridge agent_l2 vms "$(l2_element "$1")"; }
l2_forget() { nft delete element bridge agent_l2 vms "$(l2_element "$1")" 2>/dev/null || true; }

# The one reader of $VM_STATE_FILE. Two readers of one file eventually disagree.
#
# Null-test explicitly, not `.[$k] // empty`: jq's `//` also fires on `false`,
# so `gpu: false` would read back as "" (unknown).
state_field() {
  [[ -r "${VM_STATE_FILE:-}" ]] || return 0
  jq -r --arg k "$1" 'if .[$k] == null then empty else .[$k] end' "$VM_STATE_FILE" 2>/dev/null || true
}

# Running = the pid is alive. A state file whose qemu is gone is a leftover and
# must never block the next launch. The rundir check guards against pid reuse:
# the session's own teardown removes it.
session_alive() {
  local p rd
  p="$(state_field pid)"
  pid_alive "$p" || return 1
  rd="$(state_field rundir)"
  if [[ -n "$rd" ]]; then [[ -d "$rd" ]] || return 1; fi
  return 0
}

# For a VM of `kata vm --tmp`, said wherever it is listed.
tmp_note() {
  if [[ "$(state_field tmp)" == true ]]; then echo " (throwaway: deleted at poweroff)"; fi
  return 0
}

session_pid() {
  session_alive || return 1
  state_field pid
}

# --- Functional probes -----------------------------------------------------
# Both unprivileged: `kata status` must never prompt.

listens() { # $1=ip $2=port
  ss -lnt "sport = :${2}" 2>/dev/null | grep -q "${1}:${2}"
}

# Ask the proxy for an unresolvable host. The addon answers 403 before any
# upstream connection, so this works offline. Not `podman container exists`: a
# wedged mitmproxy keeps its container AND its socket while answering nothing.
#
# It does NOT prove the guest's path: this request comes from the host and never
# crosses `agent_vm input`. Only utils/audit-egress.sh, in the guest, proves that.
proxy_state() { # -> ok | wedged | down | <http code>
  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 6 \
    -x "http://${HOST_IP}:${PROXY_PORT}" http://kata-status.invalid/ 2>/dev/null || true)"
  case "$code" in
  403) echo ok ;;
  # curl says 000 for both "refused" and "connected then silent"; ss tells them apart.
  000 | "") if listens "$HOST_IP" "$PROXY_PORT"; then echo wedged; else echo down; fi ;;
  *) echo "$code" ;;
  esac
}

# The profile the RUNNING gate enforces, from its 403 body — not the configured
# one, which differs until you re-run `kata up`. Empty = not answering.
proxy_profile() {
  curl -s --max-time 6 -x "http://${HOST_IP}:${PROXY_PORT}" \
    http://kata-status.invalid/ 2>/dev/null |
    sed -n 's/^kata: allowlist\[\([A-Za-z0-9_-]\{1,\}\)\].*/\1/p' | head -1
}

# --- Guest image metadata ---------------------------------------------------
# The image is <name>.qcow2 + a <name>.json sidecar written by build-base:
#   name, version (++ per build), created (UTC), ca, history (last 10)
# A missing sidecar is never fatal: the image just reads as unversioned.
base_img() { echo "${VM_BASES_DIR}/${1}.qcow2"; }
base_meta_path() { echo "${VM_BASES_DIR}/${1}.json"; }

# Fingerprint of the proxy CA, from the world-readable copy first so this needs
# no root. Empty = unknown (no CA yet); callers must never treat that as drift.
ca_fingerprint() {
  local f
  for f in "${PROXY_CA_CERT_PUB:-}" "${PROXY_CA_CERT:-}"; do
    if [[ -n "$f" && -r "$f" ]]; then
      sha256sum "$f" 2>/dev/null | cut -c1-16
      return 0
    fi
  done
  echo ""
  return 0
}

# The CA a base was built to trust, or empty when unknown.
base_ca() {
  local f
  f="$(base_meta_path "$1")"
  if [[ -r "$f" ]] && command -v jq >/dev/null 2>&1; then
    jq -r '.ca // ""' "$f" 2>/dev/null || echo ""
  else
    echo ""
  fi
  return 0
}

# Current version of a base, or 0 when there is no readable sidecar.
base_version() {
  local f
  f="$(base_meta_path "$1")"
  if [[ -r "$f" ]] && command -v jq >/dev/null 2>&1; then
    jq -r '.version // 0' "$f" 2>/dev/null || echo 0
  else
    echo 0
  fi
}

# base_meta_write <name> — after a build, as you.
base_meta_write() {
  local name="$1" meta ver created ca
  meta="$(base_meta_path "$name")"
  if ! command -v jq >/dev/null 2>&1; then
    say "[!] jq missing — image '${name}' saved without version metadata" >&2
    return 0
  fi
  ver=$(($(base_version "$name") + 1))
  created="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  # The CA this image trusts. If the host CA is regenerated, this is the only
  # thing that shows the drift.
  ca="$(ca_fingerprint)"

  local prev='[]'
  if [[ -r "$meta" ]]; then
    prev="$(jq -c '[(.history // [])[], (del(.history))] | .[-9:]' "$meta" 2>/dev/null || echo '[]')"
  fi
  jq -n \
    --arg name "$name" --arg created "$created" --arg ca "$ca" \
    --argjson ver "$ver" --argjson hist "$prev" \
    '{name: $name, version: $ver, created: $created, ca: $ca, history: $hist}' \
    >"${meta}.tmp" && mv -f "${meta}.tmp" "$meta"
  chmod 0644 "$meta" 2>/dev/null || true
  return 0
}

# One HMP command to a qemu monitor socket (`kata vm --stop` presses the ACPI
# power button, so the guest shuts down cleanly).
# socat, nc -U or python3 — none worth a hard dependency.
qemu_monitor_send() {
  local sock="$1" cmd="$2"
  if command -v socat >/dev/null 2>&1; then
    printf '%s\n' "$cmd" | socat - "UNIX-CONNECT:${sock}" >/dev/null 2>&1
  elif command -v nc >/dev/null 2>&1 && nc -h 2>&1 | grep -q ' -U'; then
    printf '%s\n' "$cmd" | nc -U -q1 "$sock" >/dev/null 2>&1
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c '
import socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(sys.argv[1])
s.sendall((sys.argv[2] + "\n").encode())
s.close()
' "$sock" "$cmd"
  else
    return 1
  fi
}

# "base v6, built 2026-10-23 (6 days ago)" for banners and status. Past
# VM_BASE_MAX_AGE_DAYS it says a rebuild is due: a nag, the rebuild needs sudo.
base_describe() {
  local name="$1" f v created days
  f="$(base_meta_path "$name")"
  v="$(base_version "$name")"
  if [[ "$v" == 0 ]]; then
    echo "${name} (unversioned)"
    return 0
  fi
  created="$(jq -r '.created // ""' "$f" 2>/dev/null)"
  days=$((($(date +%s) - $(date -d "$created" +%s 2>/dev/null || date +%s)) / 86400))
  if ((days > VM_BASE_MAX_AGE_DAYS)); then
    echo "${name} v${v}, built ${created%%T*} (${days} days ago — rebuild due: kata build-base)"
  else
    echo "${name} v${v}, built ${created%%T*} (${days} days ago)"
  fi
  return 0
}

# --- GPU helpers (vm.sh and gpu-mode.sh) ----------------------------------
# These return 0 even with no GPU: callers do `X="$(gpu_addr)"` under `set -e`
# and report the absence themselves.

# $GPU_PCI_ADDR, else the first NVIDIA VGA/3D device, else nothing.
gpu_addr() {
  if [[ -n "${GPU_PCI_ADDR:-}" ]]; then
    echo "$GPU_PCI_ADDR"
    return 0
  fi
  local line
  line="$(lspci -Dn 2>/dev/null | awk '$2 ~ /^0(300|302):/ && $3 ~ /^10de:/ {print $1; exit}')"
  if [[ -n "$line" ]]; then echo "$line"; fi
  return 0
}

# Every PCI address in $1's IOMMU group. VFIO binds whole groups, so all of them
# go to vfio-pci together (here: the GPU + its HDA function). Returns 1 only when
# the group cannot be read at all (no IOMMU).
gpu_group_devices() {
  local addr="$1" grp
  grp="$(basename "$(readlink -f "/sys/bus/pci/devices/${addr}/iommu_group" 2>/dev/null)" 2>/dev/null)"
  [[ -n "$grp" && -d "/sys/kernel/iommu_groups/${grp}/devices" ]] || return 1
  local d
  for d in "/sys/kernel/iommu_groups/${grp}/devices/"*; do
    if [[ -e "$d" ]]; then basename "$d"; fi
  done
  return 0
}

# Driver bound to a PCI device; empty if none.
pci_driver() {
  basename "$(readlink -f "/sys/bus/pci/devices/${1}/driver" 2>/dev/null)" 2>/dev/null || true
}

# --- Misc -----------------------------------------------------------------
# A qemu `-m` size in KiB, the unit `ulimit -l` speaks (the VFIO memlock in
# vm.sh). Bare number = MiB, like qemu. Fails loudly rather than guess: a wrong
# value becomes a qemu abort mid-firmware.
mem_kib() {
  local s="${1^^}" n unit
  n="${s%[KMGT]}"
  unit="${s:${#n}}"
  [[ "$n" =~ ^[0-9]+$ ]] || {
    echo "mem_kib: cannot parse memory size '$1'" >&2
    return 1
  }
  case "$unit" in
  K) echo "$n" ;;
  "" | M) echo $((n * 1024)) ;;
  G) echo $((n * 1024 * 1024)) ;;
  T) echo $((n * 1024 * 1024 * 1024)) ;;
  esac
}
