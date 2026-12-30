# Install

Tested on one machine: Arch Linux, ASUS Zephyrus M16 (RTX 4090 Laptop + Intel
Iris Xe). Anything else is untested; `kata doctor` tells you what is missing.

```bash
# 0. install the last commit to /usr/local/lib/kata (root-owned) and link it on
#    your PATH. The checkout can then move or go. Settings and tokens
#    live in ~/.config/kata/.
./kata install

# 1. check your machine has what's needed (--gpu also checks IOMMU + VFIO)
kata doctor

# 2. install the persistent egress drop (review it first!)
#    A dedicated unit, not `systemctl enable nftables` — see the header of
#    nft/agent_isolate.nft for why enabling nftables.service can collide with
#    an existing firewall (ufw/firewalld) and cost you sshd.
sudo cp nft/agent_isolate.nft      /etc/nftables.d/
sudo cp nft/agent-isolate.service  /etc/systemd/system/
sudo systemctl enable --now agent-isolate.service

# 3. bring up bridge + nft + proxies (once per boot); first run makes the CA
kata up

# 4. build the guest image (Ubuntu cloud image + cloud-init + NVIDIA driver);
#    rebuild every few days — `kata status` says when it is due. The first run
#    refuses until the image dir exists, and prints the `install -d` for it.
kata build-base

# 5. the agent's home: one volume (400G sparse by default) that lives for a line
#    of work, seeded with dotfiles and your ssh public key
ssh-keygen -t ed25519 -f ~/.ssh/kata -C kata   # once
kata vol new main

# 6. run an agent in a sandboxed VM. The guest keeps running when you exit;
#    reconnect from any terminal, stop it from inside or with `kata vm --stop`.
kata vm --ssh
kata ssh                         # another shell in the same session
kata vm --status                 # what's running
kata vm --stop                   # clean ACPI poweroff

# 7. is it all working right now? (unprivileged, never prompts)
kata status
sudo podman logs -f agent-proxy  # live egress stream (the proxy is a rootful
                                 # container, so reading its log needs root —
                                 # `kata status` is the unprivileged half)
```

> [!IMPORTANT]
> **Never type `sudo kata`.** The CLI is self-elevating when it needs to.

Then check from the agent's side, on the **host**: `ssh kata bash -s <
utils/audit-egress.sh` (no DNS, no direct TCP, no raw sockets, proxy
reachable). The ssh config it needs is in [usage.md](usage.md#files-in-and-out).

## Configuration

Every constant lives in `config.sh` and can be overridden by exporting it before running `kata`, or in `~/.config/kata/config.sh`. Notable knobs:

- `KATA_UID`/`KATA_USER` (the host account qemu runs as), `GUEST_UID`/`GUEST_USER` (in the VM)
- `VM_VOLUMES_DIR`/`VM_VOLUME`/`VM_VOLUME_SIZE`: where the home volumes live, which one `kata vm` attaches, the default size
- `BRIDGE`/`HOST_IP`: the bridge network
- `VM_MEM`/`VM_SMP`/`VM_DISK_SIZE`: the guest **root** disk is the throwaway overlay
- `GPU_PCI_ADDR`: autodetected if unset
- `SANDBOX_HOST_PORTS`: the host ports a VM may reach. Add one for a service of yours, a local model for example, and bind it to `$HOST_IP`
- `ALLOWLIST_PROFILE`: which egress policy the gate enforces, `research` (default) / `swe` / `local`; per run: `kata up --profile NAME`, inspect with `python3 proxy/mitmproxy/allowlist.py`

Your own values, like `UBUNTU_IMAGE_SHA256` (hard-pin the guest image), go in `~/.config/kata/config.sh`, never in the tracked file, and always as `VAR="${VAR:-value}"`: it is sourced _first_, so a bare assignment silently beats the environment and every documented override stops working.

### Upstream API keys

`sudo` strips them from the environment, so they live in `~/.config/kata/env` (yours, 0600), one `KEY=value` per line, and the proxy swaps them in for `$KEY_SENTINEL`:

```bash
echo 'OPENROUTER_API_KEY=sk-or-…' >> ~/.config/kata/env && chmod 600 ~/.config/kata/env
kata down && kata up        # prints the names it loaded, never the values
```

`GITHUB_TOKEN` is the one that lets agents push: [usage.md](usage.md#code-a-branch-to-review).
