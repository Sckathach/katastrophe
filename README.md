# Katastrophe - VM sandbox with GPU access and network protection

```text
                     .-*'/
                  .-'_  (
                 . .' :  .
                /  `   _ :
           _.-*'   ._ '* ;
        .-'          `-.-'
      .'       '       ;
     /        .       .:
    .   `-.   :   .  / .
    :      `  ;  ;.+'   '
  .-;       ;    |  `-.  \_\_\/
 ; *'._     :-':  :    '.__/  \/_
`*'  `+ -'*. ; `*.  \     /\__/_
         `*-*'  *-*'       /\ \
```

A small, local lab sandbox for running untrusted agents on my machine **with GPU access.** The GPU + VM constraint is the main reason I don't use [OpenShell](https://github.com/NVIDIA/OpenShell) for the moment (I have an NVIDIA RTX 4090 with an Intel iGPU).

The agent runs in a throwaway **qemu/KVM VM**, and holds the physical GPU via VFIO passthrough. All its network egress goes through a single **TLS-terminating proxy** with a hostname allowlist, enforced in the **host kernel** so it survives a full guest compromise. That proxy also keeps the real API keys out of the sandbox, which only sees placeholders.

The code is small: 3k lines of bash and 400 of Python, so reviewing and red-teaming are easy.

## Main ideas

```bash
kata up               # network protection on the host: bridge + nft gate + TLS-terminating proxy
kata build-base       # guest image: Ubuntu + NVIDIA driver, read-only
kata vol new main     # the agent's home: one disk that the host never mounts
kata vm --gpu --ssh   # a throwaway VM on top of both, with the GPU passed through
kata vm --tmp         # more VMs beside it, volume included in the throwaway
```

Four layers, each one assuming the one inside it has failed:

| layer           | what it enforces                                                                                                                                                    | where                      |
| --------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------- |
| the VM          | `/` is an overlay deleted at poweroff; the only writable disk is the agent's own volume; no host directory is shared                                                | `scripts/vm.sh`            |
| the gate        | the guest reaches the proxy, nothing else: no DNS, no direct TCP, no raw sockets                                                                                    | `nft/agent_sandbox.nft`    |
| the proxy       | hostname allowlist on the decrypted request; the real API key swapped in for the placeholder                                                                        | `proxy/mitmproxy/addon.py` |
| the host kernel | qemu runs as its own uid, and a persistent nft rule drops everything that uid sends: an escaped qemu reaches neither the host's services, the LAN, nor the internet | `nft/agent_isolate.nft`    |

Every invariant has a runnable check: `kata test` for what the host can prove on its own, [`utils/audit-egress.sh`](utils/audit-egress.sh) for what only the agent's vantage point can answer, and [`tests/MANUAL.md`](tests/MANUAL.md) for what needs a guest, a second machine or a reboot. An invariant with no runnable check is a claim.

## Why a VM, why more than "just a VM"?

Containers are known to be vulnerable, but nowadays even a VM alone does not contain a capable agent ([Trail of Bits, 2026-08](docs/vm-escape-2026-08.md)). This project is an attempt to reduce the risks as much as possible. Details of the threat model and accepted risks are in the [threat model](docs/threat-model.md).

## Compared with OpenShell (which I may choose once it fits my needs)

[NVIDIA OpenShell](https://github.com/NVIDIA/OpenShell) is the closest larger project, and most differences are now size and shape rather than capability (checked 2026-11-02; the long version is [related-work.md](docs/related-work.md)).

|                     | katastrophe                                                           | OpenShell                                               |
| ------------------- | --------------------------------------------------------------------- | ------------------------------------------------------- |
| shape               | one laptop, ~3k lines of bash, no daemon after `kata down`            | a platform: gateway, per-sandbox supervisor, gRPC, SDKs |
| GPU in a VM         | QEMU + VFIO, verified on the 4090                                     | QEMU + VFIO, experimental                               |
| network             | a NIC on a private bridge, filtered by nft + the proxy                | **no NIC, vsock only** (better)                         |
| an escaped VMM      | has no network: a host-kernel nft rule drops everything its uid sends | no nft rules; the VM and supervisor are the boundary    |
| credentials         | placeholder swapped at the proxy                                      | providers, the same idea                                |
| TLS interception CA | one per host                                                          | **one per sandbox** (better)                            |

## With the GPU

The GPU belongs entirely to the host or entirely to the sandbox, and switching takes a **reboot**: the host cannot release the card while running, because `systemd-logind` holds a DRM fd on it for seat management. `kata gpu-mode` writes the modprobe/initramfs drop-ins that decide it at boot.

```bash
kata gpu-mode status                 # who owns it now
kata gpu-mode sandbox && sudo reboot
kata up
kata vm --gpu --ssh
```

On this laptop the panel is on the Intel iGPU, so handing the dGPU to the sandbox costs no display. `kata gpu-mode host && sudo reboot` gives it back. Details in [`docs/gpu.md`](docs/gpu.md), plus the GPU rows in [`tests/MANUAL.md`](tests/MANUAL.md).

## The code

`kata` is a dispatcher: it decides privilege and execs a script in `scripts/`. The security-relevant part fits in a handful of files:

- `nft/`: the firewall tables, for an escaped qemu, for the VMs, and between VMs
- `proxy/mitmproxy/addon.py`, `allowlist.py`: the gate and the key swap
- `scripts/vm.sh`: how qemu is launched, and the flags the escape report put there
- `scripts/net-up.sh`: the bridge, the CA, the proxy container
- `guest/cloud-init/user-data`: everything in the image
- `tests/`: the checks above

## More

- [Install](docs/install.md) and [configuration](docs/install.md#configuration)
- [Using it](docs/usage.md): volumes, files in and out, code as a branch, notebooks over an ssh forward
- [Design notes](docs/README.md): the threat model, the [rejected alternatives](docs/rejected.md), one file per subsystem
- [Security policy](SECURITY.md) · [MIT license](LICENSE)
