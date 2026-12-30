# Sessions: the image, detached VMs, and what `--status` believes

`kata vm --ssh` hands the VM to a supervisor and returns. Everything here follows from that.

## The image and its sidecar

**One image, `$VM_BASES_DIR/$VM_BASE_NAME.qcow2`, plus a `.json` sidecar**, written by `kata build-base` and nothing else. Never add an image path outside `$VM_BASES_DIR`: with two directories holding a `base.qcow2`, a fresh build lands in one while sessions keep booting the other, and it looks like unrelated defects in the VM.

The sidecar (`base_meta_write`, lib.sh) carries `version` (+1 per build), `created`, `ca` and a capped `history`.

- **`ca` is a short sha256 of the mitmproxy CA** the image trusts. `net-up.sh` makes a new CA when the file is missing; without this check, every TLS request in the VM then fails with an error that names the proxy, not the image. `kata vm` refuses a drifted image (`--force` overrides, guards B1) and `kata status` shows it red. **Empty on either side is *unknown*, never *mismatch***, and a missing sidecar is never fatal (unit B3/B4).
- **`created` drives a nag**: past `VM_BASE_MAX_AGE_DAYS` (6), `kata status` says a rebuild is due (unit B5). Not a timer: a rebuild needs the network and several minutes.

## Detached sessions and `kata ssh`

vm.sh writes the exact qemu argv to `$RUN_DIR/session.env` (`declare -p`, lossless) and starts **`vm-supervise.sh` under `setsid`**. The supervisor is qemu's parent: it waits, then removes the overlay, the tap, the run dir and the state file. vm.sh then `exec`s `ssh.sh`, with its own EXIT trap disarmed (`HANDED_OFF`).

So any number of `kata ssh` sessions can come and go, and you stop the VM with `poweroff` inside or `kata vm --stop`. Attached (serial console) sessions keep qemu in the foreground: Ctrl-C takes it down.

Load-bearing details:

- **`$VM_RUN_ROOT/NAME.json` is the registry**, one file per VM, named after its volume: `pid`, `rundir`, `slot`, `ip`, `gpu`, `attached`, `tmp`. "Running" means *that pid is alive*; a file whose pid is gone is a leftover and is cleared, never a reason to refuse a launch. One VM per volume, one VM with the GPU. Its jq write is silenced on purpose, so unit P2 renders the template: a variable it no longer passes would leave every session without a state file.
- **A VM is a slot n**: address `.n`, MAC `…:n`, tap `kata-n`, handed out under a lock. The image matches the MAC, so nothing in the VM negotiates. The default volume keeps the first slot, for `~/.ssh/config`. `agent_l2` ties tap, MAC and address together; a VM missing from its set is cut off, so `net-up.sh` refills it (`tests/l2.sh`).
- **Liveness is `/proc/$pid`, never `kill -0`** (`pid_alive`). qemu runs as the kata uid, so `kill` from *your* uid returns EPERM and a live VM reads as dead, while the same check as root says alive. `session_alive` also requires the run dir to exist, against pid reuse.
- **`--status` reports the session, never this command's flags**: it reads the state file. In `state_field`, test for `null` explicitly: jq's `//` also fires on `false`, so `gpu: false` would print as `gpu=`, which reads as "unknown".
- **`state_field`, `listens` and `proxy_state` live in lib.sh, once.** A check duplicated across callers will eventually disagree with itself.
- **vm.sh traps HUP**: a bash killed by an untrapped signal does not run its EXIT trap, and a closed terminal would leave state files, run dirs and overlays behind.
- **Never edit `vm-supervise.sh` in place while a VM runs.** Bash reads a script lazily, at a byte offset: the running (root) supervisor would continue in the *new* text. Replace it by rename. `kata install` swaps the whole directory for this reason.
- **`--stop` presses the ACPI power button** over an HMP unix socket: no password, and the VM shuts down properly. Attached sessions have no socket (stdio holds it), so there `--stop` needs `--force`.
- **`--stop --force` is SIGTERM, then SIGKILL after 5 s.** No fs sync, so the last writes may be lost; ext4's journal keeps the volume consistent.
- **A `reboot` in the VM is not a poweroff.** qemu resets in place and the overlay survives. For a clean `/`, power off.
- **`--status` is the one `kata vm` verb without sudo**: asking for a password to answer "is it up" trains you to type it.
- `ssh.sh` re-execs itself as `$SUDO_USER` when it starts as root; otherwise it would use root's `~/.ssh`.
- `kata vol new` puts your ssh **public** key in the volume. The agent owns that file and can rewrite it, which only lets it choose who may log in to the box it already controls. Never `ssh -A`: that hands the sandbox your keys.

## Throwaway VMs (`kata vm --tmp`)

A volume made at boot and deleted at poweroff (`tests/vm.sh`).

- Only `vm-supervise.sh` deletes it, and only when qemu exits 0: a poweroff, `--stop`, `--stop --force`. After a crash or a host shutdown it stays as an ordinary volume, because it may hold the only copy of the work: `kata vm --ssh NAME` opens it, `kata vol rm NAME` deletes it.
- `--tmp` refuses a name that exists: adopting a volume would delete it later.
- Nothing checks for unpushed work: the host never reads a volume.

## `kata status` needs no sudo

**A functional check proves more than a privileged read, and needs no privilege:**

```sh
curl -x http://10.201.0.1:8080 http://kata-status.invalid/     # must be 403
```

That request proves the proxy is alive *and* that the allowlist is loaded, from any uid. `nft list` and `podman ps` can both be green while the proxy answers nothing.

**What it does not prove**: it goes from the host to a local address, so it never crosses the bridge or `agent_vm input`. Egress from a VM is only proven from inside one (`audit-egress.sh`). Hence vm.sh's launch preflight runs **three** checks (bridge link, `agent_vm` table, `proxy_state`), and none replaces another.

**In vm.sh an unexpected HTTP code is a refusal, not a warning.** Anything but 403 means that something else is listening on `$PROXY_PORT`, and the VM would boot with unfiltered egress while every structural check stayed green. `status` only warns: it reports, it doesn't gate.

**`agent_isolate` is the one thing no unprivileged check can prove**: exercising a uid's drop means becoming that uid (`tests/guards.sh` I1–I3 does). `status` tries `sudo -n` and prints `unknown (needs sudo)` when it declines, because "I could not look" is not "it is broken". `kata doctor` may prompt, and only a `sudo:`-prefixed error counts as a sudo failure: nft's own "No such file or directory" means that the table is really absent.

The live log is `sudo podman logs -f agent-proxy`: `ALLOW`, `DENY`, `RONLY` (a write to a read-only host), `SPOOF`, `KEYSWAP`.

## The VM's two disks

- `/` is the **session overlay** on the image, in `$VM_IMAGES_DIR` on the host, capped at `VM_DISK_SIZE` (40G), deleted at poweroff.
- `/home/agent` is the **volume** (`/dev/vdb`).

Raising `VM_DISK_SIZE` only makes a bigger hole in the host's `/`: data belongs on the volume. The VM's `agent` user is `GUEST_UID`, the owner of every file on the volume. It equals the host's `KATA_UID` (qemu) by default, not by need.

`VM_MEM`/`VM_SMP` (32G / 10; 8G for `--tmp`) are config, and `--mem`/`--smp` override them. With `--gpu` that memory is really committed at boot (`prealloc=on`, `RLIMIT_MEMLOCK` = `VM_MEM` + 1G).

## A model on the host

A llama.cpp or Ollama server needs no code here: bind it to `$HOST_IP` (never `0.0.0.0`), append its port to `$SANDBOX_HOST_PORTS`, run `kata up` again. `NO_PROXY` covers the host's address, so the allowlist is not involved, and neither is its log.
