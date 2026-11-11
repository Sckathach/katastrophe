# Katastrophe

> [!NOTE]
> Public version of a bigger personal research project tailored to my computer and my needs.

A small, local lab sandbox for running untrusted agents **on my machine with GPU access.** The GPU + VM constraint is the main reason I don't use [OpenShell](https://github.com/NVIDIA/OpenShell) for the moment. I have an NVIDIA RTX 4090 with an Intel iGPU.

The agent runs in a throwaway **qemu/KVM VM**, and holds the physical GPU via VFIO passthrough. All its network egress goes through a single **TLS-terminating proxy** with a hostname allowlist, enforced in the **host kernel** so it survives a full guest compromise. That same proxy keeps the real API keys out of the sandbox: the guest sends a sentinel string, the proxy swaps in the real key on the way out, so an agent can spend a key it can never read.

It's about 3k lines of bash, 500 of Python and one cloud-init file: small enough to read whole, which is how it is meant to be reviewed. Writing less code is a security feature, and makes iterative updates easier.

## The idea

```bash
kata up               # host: bridge + nft gate + TLS-terminating proxy
kata build-base       # the one guest image: Ubuntu + NVIDIA driver, read-only
kata vol new main     # the agent's home: one disk that the host never mounts
kata vm --gpu --ssh   # a throwaway VM on top of both, with the GPU passed through
```

Four layers, each one assuming the one inside it has failed:

| layer | what it enforces | where |
| --- | --- | --- |
| the VM | `/` is an overlay deleted at poweroff; the only writable disk is the agent's own volume; no host directory is shared | `scripts/vm.sh` |
| the gate | the guest reaches the proxy and the git daemon, nothing else: no DNS, no direct TCP, no raw sockets | `nft/agent_sandbox.nft` |
| the proxy | hostname allowlist on the decrypted request; the real API key swapped in for the sentinel | `proxy/mitmproxy/addon.py` |
| the host kernel | qemu runs as its own uid, and a persistent nft rule drops everything that uid sends: an escaped qemu reaches neither the host's services, the LAN, nor the internet | `nft/agent_isolate.nft` |

Code comes back over git into `refs/agent/*`, for review; files come back over
ssh into an empty directory, as data. Nothing the agent produced is ever run on
the host.

## Does it work?

Validated end to end on this laptop (2026-11-02), CPU and GPU sessions:

- the egress audit, 4/4 **from inside a guest**: no DNS, no direct TCP, no raw sockets, proxy reachable;
- torch and `torch.compile` on the 4090 inside the guest;
- Claude Code installed with `npm i -g`, its login surviving a poweroff in the volume;
- the volume grown 200G → 400G in place.

Real output, trimmed (2026-11-08/09, a `--gpu` session running):

```
# host: kata test
unit    32 passed
host     4 passed   qemu runs as uid 1001, no GPU ACL for it, CA key 0600
gate    12 passed   denied hosts, spoofed Host headers, CONNECT, read-only hosts
addon   all passed  the key swap fires only on the sentinel

# host, as root: what an escaped qemu (uid 1001) can reach
  [PASS] I1   the agent uid cannot reach host loopback
  [PASS] I2   the agent uid cannot reach the bridge IP
  [PASS] I3   the agent uid cannot reach the internet

# inside the guest
$ bash utils/audit-egress.sh
  [PASS] no DNS reply (blocked)
  [PASS] direct TCP refused/timed out (blocked)
  [PASS] raw/AF_PACKET denied
  [PASS] proxy returned HTTP 200
$ echo $OPENROUTER_API_KEY
sk-kata
$ curl -s -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $OPENROUTER_API_KEY" https://openrouter.ai/api/v1/key
200
$ nvidia-smi --query-gpu=name,driver_version,memory.total --format=csv
NVIDIA GeForce RTX 4090 Laptop GPU, 615.71.10, 16376 MiB
torch 2.15.0+cu132 cuda 13.2 available True
torch.compile ok in 2.5s
```

I1–I3 exist because the first version of that rule failed them: it filtered by
destination, and an escaped qemu could still reach host loopback and the
internet. Measured, fixed, now tested; the details are in the [threat
model](docs/threat-model.md#agent-isolate--the-host-kernel-fail-safe).

Every invariant has a runnable check: `kata test` for what the host can prove
on its own, [`utils/audit-egress.sh`](utils/audit-egress.sh) for what only the
agent's vantage point can answer, and [`tests/MANUAL.md`](tests/MANUAL.md) for
what needs a guest, a second machine or a reboot. An invariant with no runnable
check is a claim.

What it does **not** defend against matters as much: the [threat
model](docs/threat-model.md) lists every boundary, where an escape lands, and
the accepted trade-offs. The biggest is a host-kernel or KVM 0-day: a VM alone
does not contain a capable agent ([Trail of Bits,
2026-08](docs/vm-escape-2026-08.md)).

## Compared with OpenShell

[NVIDIA OpenShell](https://github.com/NVIDIA/OpenShell) is the closest larger
project, and most differences are now size and shape rather than capability
(re-checked 2026-11-02; the long version is [related-work.md](docs/related-work.md)).

| | katastrophe | OpenShell |
| --- | --- | --- |
| shape | one laptop, ~3k lines of bash, no daemon after `kata down` | a platform: gateway, per-sandbox supervisor, gRPC, SDKs |
| GPU in a VM | QEMU + VFIO, verified on the 4090 | QEMU + VFIO, experimental |
| network | a NIC on a private bridge, filtered by nft + the proxy | **no NIC, vsock only** (better) |
| an escaped VMM | has no network: a host-kernel nft rule drops everything its uid sends | no nft rules; the VM and supervisor are the boundary |
| credentials | sentinel swapped at the proxy | providers, the same idea |
| TLS interception CA | one per host | **one per sandbox** (better) |

## The image

There is one guest image (`$VM_BASES_DIR/$VM_BASE_NAME.qcow2`), built by `kata build-base` from `guest/` alone, NVIDIA driver included (CUDA itself comes with torch's wheels), and it serves CPU and `--gpu` sessions alike. Every session boots it on a throwaway overlay, so anything installed outside the home dies at poweroff. Nothing is ever saved from a running session into the image: a session that might be compromised must not be able to persist into later ones.

The image carries the apt-archive toolbox (`rg`, `fd`, `jq`, `just`, …). Tools that are only downloads (`sd`, `ast-grep`, `xh`, …) are installed once per volume, into `~/.local/bin`: ask the agent inside to "install the tools", and it follows the seeded checklist `~/.agents/TOOLS.md`.

## With the GPU

The GPU belongs entirely to the host or entirely to the sandbox, and switching takes a **reboot** — the host cannot release the card while running, because `systemd-logind` holds a DRM fd on it for seat management. `kata gpu-mode` writes the modprobe/initramfs drop-ins that decide it at boot.

```bash
kata gpu-mode status                 # who owns it now
kata gpu-mode sandbox && sudo reboot
kata up
kata vm --gpu --ssh
```

On this laptop the panel is on the Intel iGPU, so handing the dGPU to the sandbox costs no display — only host CUDA. `kata gpu-mode host && sudo reboot` gives it back. Why it needs a reboot, why it costs no display, and what to verify afterwards: [`docs/gpu.md`](docs/gpu.md), plus the GPU rows in [`tests/MANUAL.md`](tests/MANUAL.md).

## Reading the code

`kata` is a dispatcher: it decides privilege and execs a script in `scripts/`.
The security-relevant part fits in a handful of files:

- `nft/agent_isolate.nft`, `nft/agent_sandbox.nft`: the two firewall tables
- `proxy/mitmproxy/addon.py`, `allowlist.py`: the gate and the key swap
- `scripts/vm.sh`: how qemu is launched, and the flags the escape report put there
- `scripts/net-up.sh`: the bridge, the CA, the proxy container
- `guest/cloud-init/user-data`: everything in the image
- `tests/`: the checks above

## More

- [Install](docs/install.md) and [configuration](docs/install.md#configuration)
- [Using it](docs/usage.md): volumes, files in and out, projects over git, notebooks over an ssh forward
- [Design notes](docs/README.md): the threat model, the [rejected alternatives](docs/rejected.md), one file per subsystem
- [Security policy](SECURITY.md) · [MIT license](LICENSE)

Local search (a searxng instance on the host) exists in the private version but
is not implemented in this public one.
