# Guest image (Ubuntu 24.04 + cloud-init)

`guest/cloud-init/user-data` replaces the old `nixos/{common,configuration}.nix`.
It is consumed **once**, by `build-base.sh`; sessions boot with cloud-init
disabled (`/etc/cloud/cloud-init.disabled`), so none of it re-runs.

Non-obvious things in there, all load-bearing:

- **cloud-init module order.** `write-files` → `ca-certs` → `users-groups` all
  run in the *init* stage, before `apt`/`packages` (config stage) and before
  `runcmd` (final stage). The consequence still relied on: the CA is trusted
  before apt runs, so apt can use the TLS-terminating proxy.
- **Nothing writes under `/home/agent`** — it's the home volume's mountpoint at
  session time. If you find yourself adding a file there, it belongs in
  `guest/configs/` + `vol.sh:seed_rows` instead (seeded into each new volume).
- **The image is the system, the NVIDIA driver, the shell and the apt toolbox
  — nothing that is only a download** (2026-11-02). Build-time cargo-binstall,
  `go install` and pipx kept shipping images missing tools on this link
  (rejected.md); those tools are a per-volume checklist, `~/.agents/TOOLS.md`.
  `cuda-toolkit` is out too: torch's wheels bring their own CUDA, and the
  toolkit's -dev packages timed the build out. `build-base` prints its duration.
- **No proxy during the build.** The provisioning boot is on qemu SLIRP with
  plain NAT; `$HOST_IP` doesn't exist yet. So the apt proxy directive and the
  static netplan are written at the **very end** of `runcmd`. Anything you add
  that needs network must go before that line. This is also why `kata
  build-base` needs neither `kata up` nor the allowlist to know about
  nodesource/starship.rs/astral.sh.
- **apt ignores `HTTP_PROXY`.** It needs
  `/etc/apt/apt.conf.d/99katastrophe-proxy`. Without it every apt call in the
  sandbox hangs until it times out.
- **Everything embedded is base64** (`encoding: b64`) except the CA. `logo.ans`
  is raw ANSI with escape bytes and cannot survive being pasted into YAML as
  text. The CA has to be plain text under a block scalar, so `build-base.sh`
  re-indents it in Python — that's why templating is a Python heredoc and not
  `sed`.
- **`VM_DISK_SIZE` is used twice and the two must agree**: `build-base.sh` grows
  the cloud image before the provisioning boot (so cloud-init's growpart expands
  the fs), `vm.sh` creates the session overlay at the same size.
- **Debian renames binaries**: `fd-find`→`fdfind`, `bat`→`batcat`. Symlinked in
  `runcmd`. And `fzf --zsh` only exists from fzf 0.48 while 24.04 ships 0.44, so
  `/etc/zsh/zshrc` falls back to sourcing the widget files.
- **Static IP, matched by glob** (`match: {name: "en*"}`), not a fixed
  `enp0s3` — the virtio-net name shifts with PCI slot, and adding a VFIO GPU
  changes the topology. Pinning it stalled boot once already.
- **No default route, no nameserver**, deliberately. Everything off-subnet is
  dropped by `agent_vm forward` anyway and the proxy does all resolution;
  configuring an unreachable resolver only converts fast failures into slow ones.
- snapd + unattended-upgrades are purged: useless here, and both generate egress
  the allowlist would otherwise have to permit.
- **The NodeSource key is embedded, not fetched by `keyid:`.** cloud-init's
  `keyid:` goes to `keyserver.ubuntu.com` over HKP, which timed out on the
  2026-10-23 build; `apt_configure` failed and apt silently fell back to Ubuntu's
  Node 18.19. The armoured key now sits in `user-data` (fingerprint
  `6F71F525282841EEDAF851B42F59B5F99B1BE0B4`, no expiry). On a NO_PUBKEY, re-fetch
  `deb.nodesource.com/gpgkey/nodesource-repo.gpg.key` and compare fingerprints.
- **`build-base.sh` matches cloud-init's own error markers** (`[ERROR]`,
  `Traceback`, `Running module … failed`), not the words "fail"/"error": those
  match package names (`node-es6-error`) and `set -o pipefail`, and a warning that
  always fires was ignored while a real failure sat in the same output.
- **The image keeps its toolchain** (`build-essential`): see `docs/gpu.md`
  for why removing it takes the NVIDIA driver with it.
