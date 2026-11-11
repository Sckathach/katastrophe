# Sessions: the image, detached guests, and what `--status` believes

`kata vm` hands the guest to a supervisor and returns. Everything here is about
the consequences of that — the session registry, the image's metadata, and why
the liveness check is `/proc/$pid` rather than `kill -0`.

## The image and its sidecar

**One image: `$VM_BASES_DIR/$VM_BASE_NAME.qcow2` plus a `.json` sidecar**,
written by `kata build-base` and nothing else. Warm bases, `--from`/`--to` and
the lineage tracking were deleted 2026-10-29 (rejected.md): a session could bake
itself into every later one, and a base built from config alone has a
provenance you can read.

The sidecar (`base_meta_write`, lib.sh) carries `version` (++ per build),
`created`, `ca` and a capped `history`. Two consequences worth keeping:

- **`ca` is a short sha256 of the mitmproxy CA** the image trusts. `net-up.sh`
  regenerates the CA whenever `$PROXY_CA_PEM` is missing and only *prints* a
  suggestion, so without this the drift is invisible until every TLS request in
  the guest fails validation — a symptom that names the proxy, not the image.
  `kata vm` refuses a drifted image (`--force` overrides, guards B1); `kata
  status` shows it red. **Empty on either side is *unknown*, never *mismatch***,
  and a missing sidecar is normal, never fatal (unit B3/B4).
- **`created` drives the age nag**: past `VM_BASE_MAX_AGE_DAYS` (6) `kata
  status` says a rebuild is due (unit B5). A nag, not a timer: the rebuild needs
  the network and a few minutes.

The bug that once forced "one namespace" is still the reason to never add an
image path outside `$VM_BASES_DIR`: `build-base` installed to one directory
while `kata vm` booted from another, both holding a `base.qcow2`, and a fresh
build landed somewhere invisible while sessions kept booting a June image —
three separate-looking guest defects that were all one stale image.

### Detached sessions + `kata ssh` (2026-08-03)

`kata vm --ssh` no longer owns the guest. vm.sh writes the exact qemu argv to
`$RUN_DIR/session.env` (`declare -p`, lossless) and hands the session to
**`scripts/vm-supervise.sh` under `setsid`**; the supervisor is qemu's parent
and does everything vm.sh's `cleanup()` used to: wait, then remove the
overlay, the tap, the run dir and the state file. vm.sh then
`exec`s `ssh.sh` and its own EXIT trap is disarmed (`HANDED_OFF`).

So: any number of `kata ssh` sessions, closing them does nothing, and you stop
the guest with `poweroff` inside or `kata vm --stop`. Attached (serial) sessions
are unchanged — qemu in the foreground, Ctrl-C takes it down, which is what a
console session should do.

Load-bearing details:

- **`$VM_STATE_FILE` is now the session registry**, not just a dashboard feed:
  it carries `pid`, `rundir`, `vol` and `attached`. "Running" means *that
  pid is alive* — a state file whose pid is gone is a leftover and is cleared,
  never a reason to refuse the next launch. One session at a time is enforced
  from it (two guests would race for `$VM_IP` and the card; qemu's image lock
  refuses a second writer on the volume anyway). Its jq write is
  best-effort and silenced, so unit P2 renders the template: a variable it no
  longer passes once left every session without a state file.
- **Liveness is `/proc/$pid`, never `kill -0`** (`pid_alive` in lib.sh, added
  2026-08-03 after it broke the first real session). qemu runs as the agent uid
  (`-run-with user=agent`), so `kill(2)` from *your* uid returns **EPERM** and
  the process reads as dead. The result was a state file that answered
  differently depending on who asked: `kata vm --ssh` launched the guest, then
  its own `exec ssh.sh` — which drops back to `$SUDO_USER` — printed "no session
  running", while the next `kata vm` (root, so `kill -0` works) refused to start
  a second one. Nothing was wrong with the VM. `session_alive` also requires the
  rundir to still exist, as the pid-reuse guard.
- **`--status` reports the SESSION, never this invocation's flags.** The
  volume is fixed at launch and `--vol` is a per-run choice, so reading it back
  from the state file is the rule. Related trap fixed 2026-09-13:
  `state_field` used `jq '.[$k] // empty'`, and jq's `//` fires on `false` as well
  as `null`, so `gpu: false` printed as `gpu=` — a present-and-false field reading
  as *unknown*. Test for `null` explicitly.
- **`state_field`, `listens` and `proxy_state` live in `lib.sh`, once.** They were
  duplicated between `kata` and `vm.sh`, and the copies diverged the moment one
  was fixed: for a few commits `kata vm --status` said `gpu=false` while `kata
status` still said `gpu=`. Same file, two readers, two answers. **A probe
  duplicated across callers is a probe that will eventually disagree with itself**
  — if two commands report on the same state, they must share the reader.
- **vm.sh traps HUP**: a bash killed by an untrapped signal does **not** run
  its EXIT trap, which is why killed terminals once left state files, run dirs
  and overlays behind.
- **Never edit `vm-supervise.sh` in place while a session runs.** Bash reads a
  script lazily, at a byte offset; the running (root) supervisor would resume in
  the *new* text at the old offset. Replace it by rename (new inode) instead.
- **`--stop` presses the ACPI power button over an HMP unix socket**
  (`-monitor unix:…`), not `ssh … poweroff`: no guest password, and the guest
  shuts down properly (the fs syncs).
  Attached sessions have no monitor socket (stdio holds it) and record vm.sh's
  pid rather than qemu's, so `--stop` refuses them by name instead of
  pretending.
- **`--stop --force` is SIGTERM, escalating to SIGKILL after 5s.** Not clean:
  no fs sync, so the volume's last writes may be lost (ext4's journal keeps it
  consistent). qemu exits 0 on SIGTERM, so the exit status cannot tell it from
  a poweroff; nothing depends on telling them apart any more.
- **A guest `reboot` is not a poweroff.** qemu resets in place, so the overlay
  survives a reboot; only qemu exiting gives a clean `/`. Stop with `poweroff`
  or `kata vm --stop` when a fresh `/` matters. (`-no-reboot` would make the two
  one; not adopted.)
- **`--status` is the one `kata vm` verb that doesn't sudo** (`privilege()`
  inspects the args). Asking for a password to answer "is the VM up" trains you
  to type it.
- `ssh.sh` re-execs itself as `$SUDO_USER` with `-H` when it starts as root
  (vm.sh execs it from a sudo'd context): otherwise it would use root's `~/.ssh`
  while a plain `kata ssh` used yours.
- `kata vol new` also seeds your ssh **public** key into the volume's
  `~/.ssh/authorized_keys` when you have one, so N terminals aren't N password
  prompts. Safe direction: a public key grants login *to* the sandbox.
  The agent owns that file and can rewrite it — all that buys it is choosing who
  may ssh into the box it already controls. Do **not** add `ssh -A`.

### `kata status` — and why it needs no sudo (2026-09-08)

This section used to be "`kata dash` and the sudo timestamp", ~60 lines about a
read-only TUI that could not read anything. The dashboard shelled out with
`sudo -n` for two nft tables, `podman ps` and two `podman logs -f` tails; `sudo
-n` never prompts, so it worked only with a cached sudo timestamp, and **this
host caches none** (hardened sudoers, `timestamp_timeout=0`-style). Every
privileged row therefore rendered red on a perfectly healthy sandbox. The
documented fixes were all bad: a NOPASSWD drop-in (installed, verified, removed
the same day), or a long-lived root helper.

The resolution was to notice the checks were the wrong shape. **A functional
check proves more than a privileged read, and needs no privilege:**

```sh
curl -x http://10.201.0.1:8080 http://kata-status.invalid/     # must be 403
```

That one request proves the proxy process is alive *and* that the allowlist addon
is loaded — from any uid — and it is strictly better than what the privileged
reads could see: during the IPv6 episode `nft list` and `podman ps` were both
green while the proxy answered nothing at all.

**What it does NOT prove, corrected 2026-09-13** (this text used to claim the
bridge and the `agent_vm` accept): the request is issued **from the host to a
local address**, so it never arrives over `virbr-agent` and never traverses
`agent_vm input`. Guest-side egress is only really proven from inside a guest —
that is what `audit-egress.sh` is for. An over-claiming health check is worse
than a missing one, because it makes you stop looking. Hence `vm.sh`'s launch
preflight runs **three** checks (link, `agent_vm` table, `proxy_state`) and none
of them subsumes another.

**In `vm.sh` an unexpected HTTP code is a refusal, not a warning** (`status`
still only warns — it reports, it doesn't gate). Anything other than 403 means
something is listening on `$PROXY_PORT` that is not our allowlist, so the guest
would boot with **unfiltered egress** while every structural check stayed green.

Everything else `status` reports comes from `ss -lnt`, `ip`,
`df`, `stat` and the world-readable `$VM_STATE_FILE`. Switching the
litellm row, while it existed, from `podman container exists` to `listens()`
dropped the last privileged read.

What survives: **`agent_isolate` is the one thing no unprivileged check can
prove** — exercising a `skuid=$AGENT_UID` drop means becoming that uid, which
needs root (`tests/guards.sh` I1–I3 does). `status` tries `sudo -n`, and when sudo declines it prints
`unknown (needs sudo)` rather than a red row, because "I could not look" is not
"it is broken". `kata doctor` is the one allowed to prompt, and it distinguishes
the two cases properly: only a `sudo:`-prefixed stderr is a sudo failure; nft's
own "No such file or directory" means the table is genuinely absent. Getting
that backwards reports a healthy host as broken, which is the bug the old
`sudo -n true` probe had.

The live log streams the dashboard also carried are `sudo podman logs -f
agent-proxy` in a pane. Better than the custom TUI, and nothing to maintain.
Note the `sudo`: the proxy is a rootful container, so that stream always needed
root. The dashboard's mistake was not needing root — it was demanding root
**non-interactively** (`sudo -n`) from a program that could not prompt.

### The guest's two disks (`VM_DISK_SIZE` vs the volume)

They read alike from inside the guest; they are unrelated:

- `/`, `/usr`, `/var` are the qcow2 **session overlay** on the image, in
  `$VM_IMAGES_DIR` on host `/`, capped at `VM_DISK_SIZE` (40G), deleted at
  poweroff. fastfetch's `disk /` line.
- `/home/agent` is the **volume** (`/dev/vdb`), `kata vol`'s file. fastfetch's
  `disk ~` line.

Raising `VM_DISK_SIZE` buys nothing but a bigger hole in host `/`: data belongs
on the volume. The guest's `agent` user takes `AGENT_UID` from the same config,
which is also the uid qemu drops to on the host.

`VM_MEM`/`VM_SMP` (32G / 10) are config, so `--mem`/`--smp` are overrides. The
guest sees ~31.3 GiB of 32G (firmware and kernel reservations). Under `--gpu`
that memory is genuinely committed — `prealloc=on` plus `RLIMIT_MEMLOCK` =
`VM_MEM`+1G — not lazily faulted.

## Known and accepted

- **`kata vm --stop` on an attached session needs `--force`.** No monitor socket
  (stdio holds it). If attached sessions stop being the exception, give them a
  `-monitor unix:` too and multiplex the console.
- **No `kata vm --detach` without `--ssh`.** "Boot it and leave it" would be a
  flag on the same machinery, not new machinery.
- **No local-model route.** A host llama.cpp/Ollama is config, not
  infrastructure: bind it to `$HOST_IP` (never `0.0.0.0`), add its port to
  `$SANDBOX_HOST_PORTS`, re-run `kata up`. `NO_PROXY` covers the host IP, so the
  allowlist is not involved.
- **One session at a time.** 1–6 VMs (one with the GPU) is a spike: per-VM IP,
  tap and state derived from a name.
