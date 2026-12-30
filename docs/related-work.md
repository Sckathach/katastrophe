# Related work

Informal field notes: runtimes/tools we considered and didn't pick, and how
this compares to NVIDIA OpenShell (the closest larger project). The point is a
3-second "how is this different", plus a place to track ideas worth stealing
later. Not exhaustive, not neutral — these are choices for *this* threat model
(a single-user laptop, GPU sometimes needed, host root out of scope).

The surviving shape — qemu/KVM + a block-volume home + host-kernel nft, with VFIO for the
GPU — isn't "best in the abstract". It's the one whose failure modes you can
read straight off the kernel. What was built and dropped is in `rejected.md`.

## Sandbox runtimes we rejected

- **gVisor (`runsc`)** — user-space syscall interception. No first-class GPU
  passthrough (nvproxy is experimental and lags drivers — and the NVIDIA module
  is the actual risk surface). Syscall overhead on compilers/installs is real.
  Adds a second runtime to patch. Right call for multi-tenant shared metal, not
  one laptop.
- **Kata Containers** — a tiny VM per container. By the time you've paid for the
  guest kernel + init + agent + virtio-fs, you *have* the VM path — but with
  another orchestrator (`containerd-shim-kata`) to audit. Its GPU story rides
  the same host CDI plumbing as rootless podman, so the VM boundary doesn't
  shield an in-driver compromise — which is exactly the problem VFIO solves
  here by removing the host driver from the path entirely.
- **Firecracker** — no VFIO/PCI passthrough, i.e. no GPU. Nothing else is against
  it.
- **Cloud Hypervisor** — a reasonable swap-in (VFIO, virtio-blk, smaller device
  model). We stayed on qemu only because it's everywhere, KVM is the ring-0 piece
  we trust, and the qemu CLI is well-trodden.
- **bubblewrap / unshare-only** — no network isolation that holds if the agent
  breaks seccomp or finds a kernel bug. The host-kernel skuid drop fires in
  ring 0 regardless of what happens inside the userns; bwrap can't offer that.
- **LXC / systemd-nspawn** — `nspawn` defaults expose more host (DBus, journald)
  than wanted; locking it down just reproduces a container boundary we decided
  was too weak for this workload anyway.
- **Qubes-style** — wrong granularity (a permanent AppVM/NetVM split of the
  whole desktop), and its value *is* not trusting host root, which this model
  already accepts as out of scope.
- **NVIDIA vGPU / MIG / SR-IOV** — consumer GPUs have none of it; licensing is
  hostile even on datacenter parts. Ruled out, which is what leaves **full VFIO
  passthrough** as the only way to give a VM real CUDA. The cost is that the GPU
  is all-or-nothing and switching sides takes a reboot; the benefit is that the
  host loads no NVIDIA driver at all while the sandbox runs.
- **CDI / rootless podman for GPU** — gives the agent
  CUDA cheaply and switches instantly, but the boundary is user namespaces and
  the host's NVIDIA module sits directly under the untrusted workload. Traded
  away deliberately.

## Egress-gate choices

- **nftables over iptables** — atomic ruleset reloads (`nft -f` all-or-nothing)
  and one tool for v4+v6; the punch-through dance in `net-up.sh` is cleaner with
  named, commented tables.
- **skuid filtering over cgroup `net_cls`/BPF** — the kata uid is already a
  stable tag (qemu drops to it after init), so a skuid rule is a one-liner; no
  BPF program to write and pin. It gates what an **escaped qemu** could do, not
  the sandbox's traffic, which arrives on the bridge and is filtered by
  `agent_vm`. That is why `agent_isolate` needs no exceptions.
- **mitmproxy over tinyproxy** — tinyproxy does SNI-layer hostname allowlisting
  in ~6k lines of C, but can't
  decrypt TLS, so it can't do L7 method/path rules, can't swap an upstream API
  key, and can't expose plaintext LLM messages to anything. Terminating TLS is
  what buys `READ_ONLY` pinning and the sentinel key swap.
- **mitmproxy over Privoxy/Squid** — those are full web proxies (more code, more
  knobs, more ways to misconfigure the allowlist). The addon is one short Python
  file.

## Image build

- **Ubuntu cloud image + cloud-init over a Nix flake** — a flake is tidier for a blank shell image, but the workload here
  is ML: binary wheels, CUDA, `pip install` of things with vendored `.so`s.
  That's NixOS's worst case, and the escape hatch (`uv`) breaks the
  reproducibility that is the reason to use Nix in the first place. The agents
  that live in this VM also know `apt`, not `configuration.nix`. cloud-init is
  an extra debug layer, but it runs exactly once at build time and the artifact
  is a plain qcow2.
- **cloud-init over packer / virt-customize** — packer needs SSH up first;
  virt-customize drags in libguestfs. A NoCloud seed ISO plus one throwaway boot
  needs neither, and the provisioning boot doubles as a smoke test of the image.
- **Integrity: verify, and let you pin.** The cloud image is checked against
  Ubuntu's published `SHA256SUMS` and the digest is printed so you can hard-pin
  it in `~/.config/kata/config.sh`. Unpinned is trust-on-first-use, and `build-base.sh`
  says so rather than implying a pin it doesn't have.

## vs NVIDIA OpenShell (re-checked 2026-11-02)

OpenShell is the closest larger project and has converged a lot. It is a
platform (gateway + per-sandbox supervisor + gRPC + container and VM compute
drivers, Linux/macOS/WSL, Rust core + Python/TS/Go SDKs); this is one laptop's
sandbox in ~3.4k lines of bash, ~600 of Python and one cloud-init file (plus
~1.6k of tests). **The honest headline now: most remaining differences are size
and shape, not capability.** Still not a migrate-wholesale target; worth
re-checking every few months.

**Where the two are the same:**

- **Subscription login.** Both do the same thing: run `claude` inside
  the sandbox and `/login`; the tokens live in the sandbox (theirs survives a
  stop in the per-sandbox overlay, ours in the volume). What OpenShell still
  lacks is *injecting* a subscription credential from outside — its `claude`
  provider is API-key only ([#620][620], closed 2026-05-29 with a docs note).
  We do not inject OAuth either; only API keys (the sentinel swap ≈ their
  providers: "agents never see real credentials").
- **GPU in a VM.** Their VM driver passes a GPU through with **QEMU + VFIO**
  (experimental, x86 only — `qemu-system-x86_64` is hardcoded, [#1780][1780]),
  with the card bound to `vfio-pci` by the operator first. That is the half
  `kata gpu-mode sandbox` does at boot on this laptop, where logind makes live
  unbind impossible (gpu.md). **Plausible, unverified**: their VM driver on a
  host already in gpu-mode sandbox.
- **Immutable image + writable overlay**, no host directory shared by default
  (`enable_bind_mounts=false`; virtiofs only when enabled).

**What only this has (the remaining reasons not to switch):**

- **The persistent host-kernel `agent_isolate` skuid drop.** An escape that is
  still uid 1001 hits a ring-0 nft drop regardless of the runtime. Their VM
  driver "installs no nftables or iptables rules"; the boundary is the VM and the
  host-side supervisor. (Their no-NIC design narrows what an in-VM attacker can
  reach in the first place, which is the other way to get there — below.)
- **A proxy where Python can run** on post-MITM plaintext, for a monitor. Their
  policy is a decision language with an
  advisor/prover, not a place to host a model.
- **No persistent control plane.** `kata down` and the host is back to "nothing
  running"; theirs is a gateway, a driver gRPC server and a supervisor per
  sandbox.
- **Size.** Small enough to read whole, which is the review method here.

**What OpenShell does better (ideas to watch / grab):**

- **No NIC at all: vsock only.** "VM sandboxes boot without a virtual NIC"; the
  supervisor on the host does DNS, policy and egress. Removes the bridge, the
  tap, `agent_vm` and any VM-to-VM path. An idea for later here.
- **Per-sandbox, per-generation keys** for the guest↔host channel, and bootstrap
  files deleted before the workload starts.
- **Per-sandbox CA** instead of one per host — a leaked CA could not decrypt
  another session.
- **Trust-on-first-use binary identity** at the proxy (calling PID → binary
  hash). Hard for us: the proxy is outside the VM and sees no guest PIDs.
- **Structured audit log** (OCSF). Ours is `ctx.log` lines; whatever replaces it
  must keep logging the gated destination, never the client's claim
  (`threat: host-spoof`), and key names, never values.
- **SSRF / IMDS hard blocks** — we have this in ring 0 already; don't borrow.

**What would change the calculus:** wanting other OSes or a team (their shape);
monitoring becoming a ruleset rather than a model (then their policy engine is in
scope); their VM driver leaving "experimental" with GPU on a
gpu-mode host verified — then our remaining delta is the skuid layer and the
size, and that is a decision to make on purpose.

[620]: https://github.com/NVIDIA/OpenShell/issues/620
[1780]: https://github.com/NVIDIA/OpenShell/issues/1780
Sources: the [OpenShell README](https://github.com/NVIDIA/OpenShell), the
[VM driver README](https://github.com/NVIDIA/OpenShell/blob/main/crates/openshell-driver-vm/README.md),
read 2026-11-02.

## Not seriously considered

Docker/Rancher Desktop (adds a VM to host a runtime we would not use),
Snap/Flatpak (desktop-app shape, portals), Anbox/WSL (irrelevant), cloud
enclaves (Nitro / Confidential VMs — cloud only).
