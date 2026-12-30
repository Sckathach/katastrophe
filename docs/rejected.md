# Rejected, with the reasoning

What was built and removed, or proposed and declined, and the argument that settled it. Read the entry before proposing it again; if you reverse one, replace it with the new argument.

## Runtimes

### A rootless VM with no host setup (SLIRP networking, gate inside the guest)

"No root, works anywhere" was the appeal. It is the weakest option: no host-kernel gate, guest root can remove the in-guest one, and TLS passes through uninspected. Keeping a weaker option around mostly invites its use. It would also bring libslirp back, half of a published escape (`threat: no-slirp`).

### A GPU container (rootless podman + CDI)

Its premise was that passing a laptop GPU into a VM needs a spare GPU, which is false here (gpu.md). The container reached the driver through ACLs on `/dev/nvidia*`, so the host's ring-0 NVIDIA module sat directly under the untrusted workload. VFIO removes that driver from the path. Never grant those ACLs to the kata uid again: that uid is now qemu, and an escape would inherit them.

### libvirt or incus instead of raw qemu

It would delete about 600–800 lines (the supervisor, the state files), not the image build. Against that:

1. **It fights `threat: qemu-device-surface`.** libvirt adds a USB controller, a memballoon and PCI root ports by default. Some switch off in XML; `sata=off`, `i8042=off` and `smbus=off` need `<qemu:commandline>`, which libvirt marks as tainted, and the device count would need checking again at every upgrade.
2. **A root daemon with a socket joins the trusted base**, and the uid drop would depend on its `seclabel` options.

incus also runs qemu as the shared `nobody`, not as a uid that `agent_isolate` can match. Also considered: **systemd-vmspawn** (small, no daemon, but young, and VFIO is not first-class), **cloud-hypervisor** (the right bet if the device surface becomes the priority: a launcher rewrite), **firecracker** (no PCI passthrough), **quickemu / Vagrant / crun-vm** (wrong shape).

### NixOS for the guest

Tidier for a blank shell image, but the workload is ML: binary wheels, CUDA, vendored `.so`s, which is its worst case. The escape hatch (`uv`) breaks the reproducibility that was the reason to use it, and the agents know `apt`, not `configuration.nix`.

## Storage

### Saving a session into the image (`--to`, warm bases)

A compromised session would persist into every later one, and a chain of bases has a provenance nobody can read. One image, built from `guest/` alone, costs a few minutes every few days.

### A shared directory (virtiofs, `--ro`/`--rw` mounts)

virtiofsd runs as root and parses what the guest sends, and it cannot drop privilege, because it must cross trees the kata uid cannot read. That made it the one privileged host process facing the guest. The home is a block volume instead; files move over ssh, code over git.

### A storage *mode* (local or USB)

A mode bundles two questions into one boolean, and two commands of one workflow can then answer differently with nothing reporting it: a home mounted here, a VM booted on another one there. The fix is having no second candidate. Paths are config; a volume on a USB key is a value of `VM_VOLUMES_DIR`.

### The USB key as a security property

Of the four reasons, only one holds, and it does not need a USB key. LUKS at rest: the host's `/` already is. Removable: the sandbox does not run while the key is out. Snapshots and rollback: a disposable volume replaces them. Images outside the agent's write reach: that is ownership and mode, identical on any disk, and it **is** the security model.

### A HuggingFace cache shared with the host

An ext4 image that was also the host's cache, attached read-only. Sound, but every switch between host and sandbox work was a mount and an unmount, for a small overlap: the host's models are GGUFs for llama.cpp, which a VM reaches as a server.

## Services and tools

### litellm in front of the providers

Its one job here was holding the real keys, and `addon.py` does that with no second service, no second port and no model-name mapping. The loss is translation between providers' APIs. If that is wanted, bring it back as an opt-in.

### A git daemon on the bridge, with two bare repositories per project

Fetch-only for the way in, append-only for the way out, reviewed on the laptop. Good isolation, but it only works on that laptop, needs a registration per project, and makes one person's machine the review step. A git server does all of it, with branch protection for the append-only part. The price is that work leaves the machine (`threat: code-out`).

### `kata run`: a task given from the host, headless

It booted a throwaway VM, cloned, ran Claude without a terminal and pushed a branch. Typed by a human, `kata ssh` and an agent inside do the same and let you talk to it. Its real use was an agent on the host commanding the VMs, and what a VM prints is untrusted input to that agent, so it needs guardrails first.

### A keyword blocklist as a guardrail

It looked like a real check of what the agent says and did nothing. Better no guardrail than a decorative one. Monitoring is a separate project; what kata owes it is a proxy that sees plaintext. Two facts for whoever builds it: chat clients stream, so a hook that fires only on complete responses never sees the model's output; and the next request contains the whole previous turn.

### An image without a compiler

The idea was that acquiring one becomes a visible act. Purging it removes `dkms`, hence the NVIDIA driver (gpu.md, "The image keeps its compiler"), and a determined agent installs one from PyPI anyway, while real work (`flash-attn`, CUDA extensions) needs it.

### A dashboard

It read privileged state with `sudo -n`, which never prompts, so on a host that caches no sudo timestamp every row was red on a healthy sandbox. The checks had the wrong shape: `kata status` proves more with none (sessions.md), and the live log is `sudo podman logs -f agent-proxy`.

### A compiled CLI, or a justfile, instead of the `kata` script

The compiled one was argument parsing and a privilege table around bash scripts, and shelled out to bash to read `config.sh`. A justfile cannot express the privilege table: `privilege()` *refuses* root for some commands and looks at the arguments (`kata vm` needs sudo, `kata vm --status` does not).

## Never do these

Each was a real mistake once.

- **`--security-opt=apparmor=unconfined` on the proxy container.** The failure it "fixes" is `--cap-drop=ALL` against the image's root entrypoint; `--user 1000:1000 --entrypoint mitmdump` is the fix.
- **`allow_unsafe_interrupts=1` to make VFIO work.** It lets the guest inject MSIs at the host, which defeats the project.
- **`sudo -n true` to ask "can I sudo".** Only a `sudo:`-prefixed error is a sudo failure; the command's own error means the thing you asked about is absent.
- **`podman container exists` or `nft list` as a health check.** Both stay green while the proxy answers nothing. Check function, not structure.
- **`sudo -E` to fix a stripped environment.** It makes the bug machine-specific.
- **`ssh -A` into a VM.** Agent forwarding hands the sandbox your keys.
- **Letting github.com take a push with any credential.** Only the sentinel's (egress.md).
- **Removing a guard to make a test pass.** Fix the test.
