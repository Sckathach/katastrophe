# Storage: one image, one volume per line of work, and the ownership classes

The split **is** the security model: anything that protects you *from* the
agent lives where the agent uid cannot write. Read this before changing a path,
and before adding any flag that selects between two of them.

## The classes

| what | path (`config.sh`) | owner | agent |
| --- | --- | --- | --- |
| the image | `$VM_BASES_DIR/$VM_BASE_NAME.qcow2` | you, 700 dir | none — parsed as root (`threat: base-poisoning`) |
| home volumes | `$VM_VOLUMES_DIR/NAME.raw` | root, 600 files, 755 dir | writes through qemu's fd only |
| git interchange | `$SHARED_STORAGE_DIR` (`src/`) | you, 755 | ro, via the git daemon |
| session overlay | `$VM_IMAGES_DIR/session-*.qcow2` | root | through qemu; deleted at poweroff |

`require_storage` (lib.sh) checks the two you-owned trees by **ownership, not
`mountpoint -q`**: medium-independent, and it asserts the invariant itself. The
failure it was written for is data loss: an unmounted mountpoint is an ordinary
root-owned directory, and a root write there lands on `/` and vanishes under the
next mount. Its refusal prints the `install -d` that creates each tree.

## The home is a volume (vm-v2, 2026-10-29 → 11-02)

`kata vol new NAME [SIZE]` makes a sparse raw file, formats it ext4 with label
`$HOME_LABEL`, and seeds it; `kata vm [--vol NAME]` attaches it with virtio-blk;
the guest's fstab mounts it **by label** at `/home/agent`. `~/.claude`, venvs,
`~/.cache/huggingface`, `~/.npm-global` and every checkout live there for the
volume's life. `kata vol rm` deletes it; `kata vol grow` extends it.

Why each piece is the way it is:

- **Raw, with `format=raw` explicit** (unit V2). qemu opens disks as root before
  its uid drop; a raw file has no metadata for an escaped qemu to poison. A
  *probed* format is chosen by the image's first bytes, which the guest writes:
  a qcow2 header naming a host file as its backing file is the CVE-2008-2004
  class.
- **The host never mounts a volume.** Everything in it after creation is
  guest-written; mounting means the host kernel's ext4 parsing attacker data as
  root (`debugfs` is the same in userspace). Files leave through the guest.
- **Seeding without a mount**: `mkfs.ext4 -d STAGE` fills the new filesystem from
  a staging dir (dotfiles, the agent-CLI links, your public key). Uids carry
  over, so stage as the agent. Seeding happens once; update a file in a live
  volume with `scp FILE kata:PATH` (README's `Host kata`).
- **Growing parses nothing**: `kata vol grow` only extends the file
  (`truncate`), refused while attached (qemu sizes the disk at boot) and for a
  shrink. The guest's `x-systemd.growfs` grows the ext4 at the next mount.
  200G → 400G verified 2026-11-02.
- **One writer**: qemu's image lock refuses a second session on the same file.
- **Sparse**: a 400G volume costs what is written. ext4's journal is 1 GiB on a
  filesystem that size, which is most of a fresh volume's "used". `discard=unmap`
  lets the guest's fstrim return freed blocks. Oversubscribing the host disk is
  allowed and fails as ENOSPC in the guest if everything fills at once.
- **Login once per volume.** OAuth session tokens live in `~/.claude` on the
  volume — bounded, revocable, fixed-cost — and are the **only** credentials
  there. Real API keys stay on the host (`$UPSTREAM_KEYS_FILE`). Deleting a
  volume does not revoke its token server-side: revoke old sessions in the
  account settings now and then.
- **The HF cache lives in the volume** (2026-11-02). A read-only cache image
  shared with the host was built and reverted: if it is also the host's cache,
  every switch between host and sandbox work is a mount/umount, and the overlap
  is small (host models are GGUFs for llama.cpp, which the sandbox reaches as a
  server). Measured cost of not sharing: torch's ~3 GB in 20 min through the
  proxy on this link.

Traps:

- **`nofail` cuts both ways.** A missing volume boots the guest into the image's
  empty `/home/agent` instead of emergency mode. Looks like "my files are gone";
  `findmnt /home/agent` says `/dev/vdb ext4` when it is right.
- **Nothing may be baked under `/home/agent` in the image**: it is a mountpoint,
  so image content there is shadowed. Per-user config is seeded instead.
- **Never embed a host absolute path in what the guest reads**: links in the
  seed are relative (`../.agents/AGENTS.md`) for that reason.
- **Moving files out**: treat everything as untrusted and pull into a **fresh,
  empty directory**, never into `~` or a repo. A hostile server naming paths
  outside the target is the scp CVE-2019-6111 class, later rsync's too. Format
  discipline: safetensors/npy/json, never unpickle a VM's output.

## The image

One image, built by `kata build-base` from `guest/` alone, never from a running
session: no warm bases, no `--to` (rejected.md). It holds the system, the NVIDIA
driver, the shell and the apt toolbox; download-only tools are installed per
volume from `~/.agents/TOOLS.md`. See guest-image.md.

## config.local.sh is sourced FIRST

Every declaration in `config.sh` is `VAR="${VAR:-default}"`, so an override in
`config.local.sh` or the environment just wins. **A bare assignment in
`config.local.sh` is a silent trap**: normal use is identical, and every
*override* — the README's, and the ones tests need to point the code at a
fixture — stops working with no error. It once disabled a guard test for a day:
the override was ignored, vm.sh ran against the real path, sailed past the guard
and died at the stopper. `unit.sh` C1 asserts the contract. Generalises: when a
test fails, ask whether it still reaches the thing it names.

## Don't reintroduce

- **ACLs on `/dev/nvidia*` for the agent uid** (`grant_gpu_acls`, the old
  container era). The process running as that uid is qemu after its drop, so the
  ACLs gave an escaped qemu the NVIDIA driver's ioctl surface — the ring-0 surface
  VFIO removes. `tests/host.sh` H2.
- **A storage mode** (`KATA_STORAGE=local|usb`, 2026-09-13): a mode bundles two
  questions into one boolean, and two halves of one workflow then answer it
  differently with nothing reporting the disagreement. Paths are config; nothing
  selects between two candidates. The USB key, when it comes back, is a value of
  `VM_VOLUMES_DIR`, not a mode.
