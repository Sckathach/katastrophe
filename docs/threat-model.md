# Threat model

What this sandbox defends against, what it accepts, and where the load-bearing
controls are. This is the one document in the repo that is **not derivable from
the code** — everything else worth knowing lives in script comments
or `tests/`.

Each threat has a **slug**, and code comments cite it as `(threat: base-poisoning)`.
Slugs, not numbers, because a citation should tell you what it is without a
lookup. Grep for a slug to find every place that depends on it.

Proof, not prose: an invariant with no runnable check is a claim. See
[docs/testing.md](testing.md) — `kata test` runs what can be run,
`tests/MANUAL.md` is the short list of what genuinely cannot be.

Legend: **L** likelihood · **I** impact · **S** status
(`accepted`, `mitigated`, `partial`, `open`).

## The shape in one table

| Outer wall | qemu runs as | a *runtime escape* lands as | egress gate |
| --- | --- | --- | --- |
| KVM + IOMMU | the kata uid | **the kata uid**, not root | host nft, survives guest compromise |

Guest-root inside the VM is **not** an escape — it stays behind KVM and touches
nothing on the host. The middle column is where a *real* hypervisor escape puts
the attacker.

## The 2026-08 escape report

[vm-escape-2026-08.md](vm-escape-2026-08.md) summarises and links it:
an agent escaping qemu/KVM on a developer laptop, three times, in about twelve
hours. It is the first public account of the exact boundary this project is built
on failing, and it is the reason several flags in `vm.sh` exist. Our reading:

| his escape | us |
| --- | --- |
| host kernel CVE (Januscape) | **applies.** He ran Debian 12 oldstable with `mitigations=off`. We run `linux-hardened`, `pti=on`, full LSM stack, `audit=1`, current qemu, `vmscape` mitigated. His strongest recommendation — "a distribution with rapid updates is now a requirement" — we satisfy. |
| **libslirp** (CVE-2026-9539 + an unmarked fix) | **structurally absent.** See `no-slirp` below. |
| the 0-day chain | **partially.** VAPIC/SMRAM → `qemu-device-surface`. KVM `paging64_invlpg()` → **applies, irreducible**, this is `kernel-cve`. The libslirp heap-spray that located the hijacked callback → absent. The CUPS pivot → `agent_vm` accepts only the sandbox ports, so host :631 was never reachable. |

**What it means for this model.** `kernel-cve` is the **load-bearing** acceptance, and everything else here is defence in depth around a hole we cannot close. That is why host compromise is *assumed and bounded* (the last section), not out of scope.

His recommended fix is Firecracker, which has no PCI
bus and therefore no VFIO. A project built around a passed-through GPU cannot
take that advice. The candidate that fits is Cloud Hypervisor — same minimal
device model, but it supports VFIO and virtio-fs. Filed, not done.

## no-slirp — the escape we do not have

- **L/I/S**: n/a / n/a / **do not regress**
- `vm.sh` attaches the guest with `-netdev tap` (a tap device it creates on
  `$BRIDGE`). **In a session, libslirp is not linked into the process**, so his
  second escape — and the heap-grooming primitive his third one relied on — have
  no target.
- **The exception, stated rather than glossed: `build-base.sh` uses `-nic user`,
  i.e. SLIRP.** It has to — it runs unprivileged (`kata build-base` refuses
  root), and a tap on the bridge needs root. The risk is genuinely different
  there: no agent is in the loop, the workload is Ubuntu's cloud image running
  *our* cloud-init, and the process runs as you rather than as uid 1001. But it
  *is* network-facing (apt, nodesource), so "libslirp is absent" is a claim about
  the session path only. Do not let it drift into a claim about the project.
- **`-netdev user` must never come back.** It is the single easiest fix for any
  networking problem — no bridge, no root, no `qemu-bridge-helper` — and taking it
  would hand back an entire published escape chain. If the bridge is broken, fix
  the bridge.

## qemu-device-surface — every emulated device is reachable

- **L/I/S**: med / critical / mitigated
- Guest userspace talks to every device qemu instantiates, and qemu instantiates
  a great many by default. Measured with `info qtree`: **26 device types before,
  14 after**.
- Two removals are not generic hygiene; they come from named bugs in the report:
  - **VGA.** q35 creates a stdvga with 16MB of vgamem regardless of any display
    backend. `-display none`, which we already passed, removes the *backend* and
    **not the device** — verified in `qtree`, and this is exactly the footnote in
    his bug table: the QEMU panning-buffer overflow went unused only because no
    display listener reached the renderer. `-nodefaults -vga none` removes the
    device. Costs nothing; the console is serial.
  - **SMM.** His chain opened with "VAPIC's unchecked ROM alias could overlap
    locked SMRAM". `kvmvapic` has no off switch, but `smm=off` means there is no
    SMRAM to overlap and no SMM to execute in. Safe here because we boot SeaBIOS
    with no pflash and no secure boot. **This is the flag most likely to break a
    boot** after a qemu or image change — bisect from it first.
- The rest is provably unused: virtio-blk boot (`sata=off`, no default `ide-cd`),
  no graphical input (`i8042=off`), no USB, no parallel port, `smbus=off`,
  kvm-clock (`hpet=off`), `vmport=off`.
- **Do not drop `-nodefaults` to make a device appear.** Add that device
  explicitly instead, so the addition is visible in review.
- Checked by: `tests/unit.sh` (the flags are present), `tests/MANUAL.md` (the
  guest boots and the qtree is what we claim).

## Trust boundaries

1. **The kata uid (1001).** Kernel DAC, the persistent `agent_isolate` skuid
   chain and the storage ownership split all hang on this uid. Anything crossing
   uid 1001 → another uid on the host (root included) breaches the sandbox.
2. **The host bridge.** The guest lives behind KVM; the bridge is its only
   host-exposed surface, and `agent_vm` filters everything off it.
3. **The IOMMU, under `--gpu`.** A passed-through GPU can DMA, and the IOMMU is
   what confines that DMA to guest memory. Interrupt remapping is the half that
   protects *host* integrity.
4. **Host root / the host user.** Out of scope — both can disable every control.

---

## qemu-uid-drop — an escape lands soft

- **L/I/S**: n/a / n/a / **do not remove**
- `vm.sh` launches qemu with `-run-with user=kata`, so the vCPU thread — the
  thing a hypervisor escape actually rides — is uid 1001 by the time the guest
  executes its first instruction. The escape therefore lands *inside*
  `agent-isolate`'s jurisdiction instead of as root.
- This is why the whole model can hang off one uid. Everything below that says
  "an escaped qemu" is relying on it.
- Checked by: `tests/MANUAL.md` (needs a running session).
- On a live session, `/proc/<qemu pid>/status` shows uid 1001, `CapEff: 0`, `NoNewPrivs: 1`, `Seccomp: 2`. qemu runs with
  `-sandbox on,obsolete=deny,spawn=deny,resourcecontrol=deny`. `elevateprivileges`
  is deliberately absent: `deny` blocks the set*uid that `-run-with` itself
  performs, and `children` cannot set `no_new_privs` on this qemu.

## agent-isolate — the host-kernel fail-safe

- **L/I/S**: n/a / n/a / **do not remove**
- A persistent nft table in `/etc/nftables.d/`, loaded by its **own** systemd
  unit, dropping **everything** a uid-1001 socket sends. qemu runs as that uid
  and needs no network, so an escaped qemu reaches nothing: not the LAN, the
  tailnet, host loopback, the proxy, or the internet.
- It is the only control that survives a compromise of *everything else here* —
  the guest, qemu, the proxy, the bridge rules. `net-up.sh` refuses to start
  without it.
- A dedicated unit rather than `nftables.service`, so it cannot collide with
  whatever else filters on the host: ufw/firewalld own the `ip`/`ip6` families,
  this is `inet` and every rule is skuid-qualified.
- **Not a destination list, and no exceptions.** Traffic to any of the host's own
  addresses leaves through `lo`, so accepting `oifname "lo"` would give an escaped
  qemu 127.0.0.1, the proxy and, through it, the internet. Checked by
  `tests/guards.sh` I1–I3.

## host-spoof — the gate must judge the destination

- **L/I/S**: high / critical / mitigated
- mitmproxy's `request.pretty_host` prefers the client's `Host:` header. A gate
  that judges it audits a name the client chose and forwards to a destination it
  never looked at: **one curl flag reaches any address on the machine**, host
  loopback, the LAN and the tailnet included. `agent_isolate` cannot help: that
  socket belongs to mitmproxy as uid 1000, not to the guest.
- Worse than the hole: the log then says `ALLOW pypi.org` for traffic delivered
  to `127.0.0.1`. A monitor reading attacker-controlled
  data reports the attacker's story, confidently.
- **Mitigation**: `Egress._gate` judges `request.host` (the request line / the
  CONNECT authority) and additionally **refuses any mismatch** with the `Host:`
  header — shared origins (`*.run.app`, HF Spaces, Pages, any CDN) route on the
  header, so an allowlisted destination plus a foreign `Host` still reaches
  attacker content. Nothing legitimate ever sends a mismatch: the guest has no
  resolver and reaches everything by name through this proxy.
- Checked by: `tests/gate.sh` D1–D3 (as deployed, incl. non-arrival at a
  loopback listener) and `proxy/mitmproxy/test_addon.py`.

## allowlist-drift — the list only ever grows

- **L/I/S**: med / med / partial
- Every host on the allowlist is a potential exfil channel. PyPI's publish
  endpoint, HF model uploads and GitHub gists are exfil *by design*.
- **Mitigation (composition)**: hosts live in groups composed into profiles
  (`swe` / `research` / `local`), so a SWE session does not carry a model
  registry. `kata up --profile NAME`; an unknown name refuses to load rather than
  falling back to anything.
- **Mitigation (matching)**: entries are **literal**, not regex: in a
  deny-by-default list, one unescaped dot *widens* the pattern. A leading dot means "this name and any
  subdomain"; anything else is exact.
- **Mitigation (method)**: `READ_ONLY` pins hosts that have no business receiving
  a body, with a per-host path escape hatch. The important one is
  `github.com: ("/git-upload-pack",)` — fetch is a POST to that path, push is a
  POST to `/git-receive-pack`. Where a VM can push to is in `code-out`.
- **Be honest about what the pin buys**: it removes bulk upload, not the channel.
  A GET still carries data in a path or query string, just slowly and visibly.
- Re-justify the list periodically; nothing else ever shrinks it.
- Checked by: `tests/gate.sh` D0/D6/D8/D9, `test_addon.py`.

## key-swap — spending a key the sandbox cannot read

- **L/I/S**: low / high / mitigated
- Real upstream keys live in `$UPSTREAM_KEYS_FILE` on the host (yours, 0600;
  `net-up.sh` **refuses** anything looser, and *parses* the file rather than
  sourcing it — it is data, and `source` would run a fat-fingered edit as root).
  The guest sends the sentinel `sk-kata`; the addon substitutes the real key on
  the way upstream.
- **The one rule not to relax: the swap fires iff the presented credential is
  literally the sentinel.** Not when one is missing, not when a real one is
  present. Claude Code, Codex and Gemini CLI send OAuth bearer tokens to the same
  hosts we hold API keys for, and an unconditional inject moves a subscription
  session onto metered billing **silently** — no error, nothing in the logs.
  Booting the VM cannot catch that, because the bad case looks like success.
- The swap keys on the **gated destination**, never on the client's claim (see
  `host-spoof`: otherwise `Host: api.anthropic.com` aimed anywhere would install
  the real key into that request).
- The addon logs key *names*, never values — `podman logs` is wheel-readable.
- Checked by: `test_addon.py` (both directions; the stub can hold a fake key,
  this host holds none).

## code-out — where work leaves to, and an open channel both ways

- **L/I/S**: high / med / accepted
- `github.com` takes a push with your `GITHUB_TOKEN` only, and none without it.
- What is there must be treated as readable by the agent and as **hostile input**:
  every agent writes there, so one bad VM can reach the others
  through text.
- **The rule that keeps the VM meaningful**: nothing an agent can write there is
  executed on your machine unread. A protected `main` is the server's side of it
  and is **not checked here**.
- The guest never sees the token, but all VMs share it, so the server cannot tell
  them apart. Scope it to the repositories agents work on.
- **Why a GitHub push needs the sentinel**: any other credential could belong to
  the attacker, and a push to their repository looks like normal work.
- Checked by: `test_addon.py` ("push").

## vm-to-vm — one VM posing as, or attacking, another

- **L/I/S**: low / med / mitigated
- `agent_l2` (nft, bridge family) lets a tap send only with its own MAC and
  address; `isolated` bridge ports exchange no frames. Both are host-side.
- Checked by: `tests/l2.sh`, with controls that remove each mechanism.

## mitm-ca — the proxy is a CA the guest trusts

- **L/I/S**: low / high / partial
- mitmproxy holds a per-deployment CA private key (0600) that the guest trusts.
  Whoever reads that key can mint valid leaf certs for any allowlisted host as
  far as the guest is concerned.
- **Mitigation**: per-deployment, never shared across hosts; the private key
  never leaves the host; only the public cert is published and baked into the
  guest trust store at image-build time. The addon must never log request bodies.
- **Drift is the practical failure, not theft.** `net-up.sh` regenerates the CA
  whenever the file is missing, so the image can end up trusting a CA that no
  longer exists — and every TLS request in the guest then fails validation with a
  symptom that names the *proxy*, not the image. The image's sidecar carries a
  `ca` fingerprint and `kata vm` refuses a drifted image (`--force` overrides).
  Empty on either side is *unknown*, never *mismatch*.
- **Open**: no automated rotation. Rotate by clearing the CA dir, re-running
  `kata up`, and re-running `kata build-base`.

## dns-raw-exfil — channels the proxy cannot see

- **L/I/S**: low / high / mitigated
- The gate only sees HTTP(S) it intercepts. Direct UDP/53 to a public resolver
  (DNS tunnelling) or raw/AF_PACKET frames would be blind spots.
- **Mitigation**: the guest needs no resolver — it reaches the proxy by IP, and
  is configured with **no default route and no nameserver at all**, deliberately.
  `agent_vm forward` is `policy drop`, so nothing off-subnet is routed, UDP/53
  included.
- **AF_PACKET**: raw frames reach only the bridge, which is not L2-bridged to any
  physical wire. A guest-internal concern rather than a host one.
- Checked by: `utils/audit-egress.sh` T1–T4, **from inside the guest** — the
  host cannot answer these on the guest's behalf, which is why that script is
  deliberately not in `kata test`.

## nft-misconfig — the gate is only there if it is loaded

- **L/I/S**: low / high / mitigated
- If `agent_vm` is missing or the ingress accepts never landed, the guest either
  reaches the host directly or reaches nothing — and both look like a guest bug.
- **Mitigation**: `vm.sh` preflights three *independent* things and refuses on
  any of them: the bridge link, `nft list table inet agent_vm`, and a functional
  proxy check. None subsumes another (see below). `net-down.sh` is idempotent, so
  re-running `net-up.sh` resets to a known state.
- **A health check that over-claims is worse than a missing one**, because it
  makes you stop looking. `kata status`'s 403 probe proves the proxy is alive and
  the addon is loaded, from any uid — but it is issued host→loopback, so it never
  traverses the bridge or `agent_vm`. Guest-side egress is only ever proven from
  inside a guest.
- **In `vm.sh` an unexpected HTTP code is a refusal**, not a warning: anything
  other than 403 means something is listening on the proxy port that is not our
  allowlist, and the guest would boot with unfiltered egress while every
  structural check stayed green.
- Checked by: `tests/guards.sh` E1–E5.

## container-hardening — the proxy container

- **L/I/S**: low / med / mitigated
- Rootful podman, `--network=host` bound only to the RFC1918 bridge IP,
  `--cap-drop=ALL`, `--security-opt=no-new-privileges`, a known upstream image,
  under the **default** podman AppArmor profile.
- **Do not add `apparmor=unconfined`.** If the container does not start, the
  cause is `--cap-drop=ALL` colliding with the mitmproxy image's root entrypoint (a `stat` needing
  `CAP_DAC_READ_SEARCH`, then a su-exec needing `CAP_SETUID`/`CAP_SETGID`); the
  fix is `--user 1000:1000 --entrypoint mitmdump`, which skips the wrapper.

## storage-persistence — the volume survives the session

- **L/I/S**: low / med / accepted
- `/` is a throwaway overlay; `/home/agent` is a **volume** (`kata vol`) that
  lives for a line of work, so an implant there persists for the volume's life —
  in dotfiles, venvs, `~/.local/bin` tools, the HF cache, checkouts. By design:
  real work needs persistence.
- Accepted in exchange: everything in the volume can be stolen or tampered with
  by the agent. Fine for OAuth session tokens (bounded, revocable, fixed-cost)
  and exactly why real API keys stay on the host (`key-swap`). A tampered model
  file loads in a later session: prefer safetensors, distrust
  `trust_remote_code`.
- **Mitigation — the bounds**: nothing from a session reaches the image (it is
  built from `guest/` alone, `base-poisoning`); a volume is
  disposable (`kata vol rm`, a fresh one per line of work); the host never
  mounts one; files pulled out land in a fresh empty directory and are treated
  as untrusted (scp CVE-2019-6111 class); code comes back as
  a branch to review (`one-way-trust`).

## base-poisoning — root parses what the agent may have written

- **L/I/S**: low / critical / mitigated
- `vm.sh` opens the image and the volume **as root** (qemu before its uid drop),
  and qcow2 parsing is a code-execution surface. An agent-writable image would be
  a host-code-exec path that needs no hypervisor escape at all.
- **Mitigation, the image**: `$VM_BASES_DIR` is you-owned 0700, out of the
  agent's reach (guards W4); its only writer is `kata build-base`, as you, from
  config — never a session.
- **Mitigation, the volume**: it *is* agent-written, so it carries no metadata to
  parse: **raw**, attached with an explicit `format=raw` (unit V2). A probed
  format would be chosen by the guest's bytes — a qcow2 header naming a host file
  as its backing file (the CVE-2008-2004 class). The host never mounts it.
- Cited in code as `(threat: base-poisoning)`. Checked by: `tests/guards.sh` W4,
  `tests/unit.sh` V2, `tests/MANUAL.md` (the live write attempt).

## one-way-trust — what comes back is read, not run

- **L/I/S**: med / high / partial
- Code may flow you → sandbox freely; the reverse is *inspect and read only*. A
  model pickle, a `trust_remote_code=True` repo, a `Makefile` or a
  `pip install -e .` of an agent-authored tree all run arbitrary code as whoever
  loads them.
- **Mitigation**: code comes back as a branch on a git server (`code-out`), and git
  objects are data, so a fetch runs nothing. Files come over ssh into a fresh,
  empty directory.
- **Partial, because the last step is you**: nothing here can stop you from
  building an unread branch. Look first at what runs by itself: CI configuration,
  package scripts, `Makefile`s, editor tasks.
- An agent on the host that reads what a VM wrote is in the same position, and
  text is enough to steer it. Give it its own user, without your files, sudo or
  the ssh key to the VMs.

## gpu-firmware-persistence — can the guest write to the card?

- **L/I/S**: low / critical / **open**
- Under `--gpu` the guest owns the real 4090 and drives it with its own NVIDIA
  driver. `nvidia-driver` below explains why that is an *improvement*. This entry
  is the question that improvement does not answer: **can a guest with full
  control of the card write persistent state to it** — VBIOS, GSP firmware?
- If it can, that state survives `kata gpu-mode host` and the reboot, and then
  the *host* driver binds a card an untrusted guest modified. The reboot's PCI
  reset clears device state; it does not clear flash.
- Signed firmware very likely prevents this on this generation. "Very likely" is
  not the standard the rest of this file holds itself to, and `--gpu` is the
  feature the project exists for.
- **Unanswered, deliberately visible.** Resolving it means establishing whether
  signature enforcement covers every writable region the guest can reach, not
  whether `nvflash` happens to refuse. Until then, treat a `--gpu` session as
  potentially permanent in a way a CPU session is not.

## kernel-cve / qemu-escape / nvidia-driver / sudo-cve — the CVE floor

- **L/I/S**: low / critical / accepted
- The guest reaches the host kernel through KVM, virtio and (under `--gpu`) VFIO.
  `vm.sh`, `net-up.sh` and `vol.sh` run under `sudo`. There is no defence here
  beyond a hardened kernel and prompt updates.
- **VFIO makes one of these strictly better.** The host unbinds the card and
  loads no NVIDIA module at all while in sandbox mode; the driver facing the untrusted workload runs
  *inside* the guest. The residual is `vfio-pci` + the IOMMU — much smaller and
  much better audited. Never give the kata uid an ACL on the device nodes.
- **Interrupt remapping is the security gate for passthrough**, and it is a hard
  requirement: without it VFIO needs `allow_unsafe_interrupts=1`, which lets the
  guest inject MSIs at the host and defeats the entire project. `kata doctor
  --gpu` refuses rather than falling back. **Never add that flag to make things
  work.**
- The whole IOMMU group is passed together (a kernel requirement); `kata gpu-mode
  status` shows it, so you can confirm it holds nothing but the GPU and its audio
  function.

## The two tiers, and what "out of scope" means

"Out of scope" can mean two things. One of them is *someone else's problem*. The other
is *we cannot prevent this, so we bound what it costs* — and that is not the
same as not caring.

> **Tier 1 — containment.** Keep the agent in. Everything above this line.
>
> **Tier 2 — blast radius.** Assume tier 1 eventually fails. Make host root on
> *this laptop* worth as little as possible.

**Tier 2 is a real control, not a disclaimer.** `kernel-cve` is unfixable and
load-bearing; the report is an existence proof that a capable agent finds that
class of bug in hours. The only lever left is what an attacker gets on arrival.
So: personal files, keys to other machines, tailnet credentials, the password
manager and browser sessions do not belong on the machine that runs the sandbox.
Real API keys are the deliberate exception — they are on the host in
`$UPSTREAM_KEYS_FILE` precisely so the *guest* cannot read them, and they are
revocable, which is what makes that trade acceptable.

This tier's work is an **inventory** of your own machine: `~/.ssh`, cloud and forge
credentials (`~/.config/gh`, `~/.npmrc`, `~/.netrc`), browser profiles, and a
running `tailscaled`, which is a credential *and* a route to everything else on
the tailnet. Write it down and check it again now and then: one that lives in your
head cannot tell you when you are finished.

**Genuinely out of scope** — someone else's problem, or a different project:
physical access, firmware attacks against the host, Spectre-class side channels,
multi-tenant or team use, non-Linux hosts, and hot-reloadable policy (restart the
proxy).

Don't file the tier-2 items as failures. "Accepted" everywhere above means an
intentional trade-off given exactly this model — one laptop, one user, and now an
explicit assumption that the outer wall is not permanent.
