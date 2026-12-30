# Guest image (Ubuntu 24.04 + cloud-init)

`guest/cloud-init/user-data` defines the image. It is consumed **once**, by `build-base.sh`; sessions boot with cloud-init
disabled (`/etc/cloud/cloud-init.disabled`), so none of it re-runs.

Non-obvious things in there, all load-bearing:

- **cloud-init module order.** `write-files` → `ca-certs` → `users-groups` all
  run in the *init* stage, before `apt`/`packages` (config stage) and before
  `runcmd` (final stage). The consequence still relied on: the CA is trusted
  before apt runs, so apt can use the TLS-terminating proxy.
- **Nothing writes under `/home/agent`** — it's the home volume's mountpoint at
  session time. If you find yourself adding a file there, it belongs in
  `guest/configs/` + `vol.sh:seed_rows` instead (seeded into each new volume).
- **Downloads are in the image, but cannot fail it.**
  `guest/image/provision.sh` retries each three times, then prints MISSING, which
  `build-base` repeats.
- `cuda-toolkit` is not in the image: torch's wheels bring their own CUDA, and its
  -dev packages are several GB. nvcc is `pip install nvidia-cuda-nvcc-cu13`.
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
- **Static address, matched by MAC**: one netplan stanza per slot, so the MAC that
  vm.sh gives the VM decides its address (sessions.md). Never match an interface
  name like `enp0s3`: it shifts with the PCI slot, and a VFIO GPU moves it.
- **Ubuntu's updates are installed at build time** (`package_upgrade`), and the
  apt timers are off: a VM lives for days, and the next build is the update. A
  new kernel can come with it, and the NVIDIA module is built for it by dkms.
- **No default route, no nameserver**, deliberately. Everything off-subnet is
  dropped by `agent_vm forward` anyway and the proxy does all resolution;
  configuring an unreachable resolver only converts fast failures into slow ones.
- snapd + unattended-upgrades are purged: useless here, and both generate egress
  the allowlist would otherwise have to permit.
- **The NodeSource key is embedded, not fetched by `keyid:`.** cloud-init's
  `keyid:` goes to `keyserver.ubuntu.com` over HKP, and when that
  times out, apt silently falls back to Ubuntu's older Node. The armoured key now sits in `user-data` (fingerprint
  `6F71F525282841EEDAF851B42F59B5F99B1BE0B4`, no expiry). On a NO_PUBKEY, re-fetch
  `deb.nodesource.com/gpgkey/nodesource-repo.gpg.key` and compare fingerprints.
- **`build-base.sh` matches cloud-init's own error markers** (`[ERROR]`,
  `Traceback`, `Running module … failed`), not the words "fail"/"error": those
  match package names (`node-es6-error`) and `set -o pipefail`, and a warning that
  always fires hides the real failure next to it.
- **The image keeps its toolchain** (`build-essential`): see `docs/gpu.md`
  for why removing it takes the NVIDIA driver with it.
