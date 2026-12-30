# Storage: one image, one volume per line of work, and the ownership classes

The split **is** the security model: anything that protects you *from* the
agent lives where the kata uid cannot write. Read this before changing a path,
and before adding any flag that selects between two of them.

## The classes

| what | path (`config.sh`) | owner | agent |
| --- | --- | --- | --- |
| the image | `$VM_BASES_DIR/$VM_BASE_NAME.qcow2` | you, 700 dir | none — parsed as root (`threat: base-poisoning`) |
| home volumes | `$VM_VOLUMES_DIR/NAME.raw` | root, 600 files, 755 dir | writes through qemu's fd only |
| session overlay | `$VM_IMAGES_DIR/session-*.qcow2` | root | through qemu; deleted at poweroff |

`require_storage` (lib.sh) checks the image tree by **ownership, not
`mountpoint -q`**: medium-independent, and it asserts the invariant itself. The
failure it prevents is data loss: an unmounted mountpoint is an ordinary
root-owned directory, and a root write there lands on `/` and vanishes under the
next mount. Its refusal prints the `install -d` that creates it.

## The home is a volume

`kata vol new NAME [SIZE]` makes a sparse raw file, formats it ext4 with label
`$HOME_LABEL`, and seeds it; `kata vm [NAME]` attaches it with virtio-blk;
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
- **The HF cache lives in the volume**, not shared with the host (rejected.md).

Traps:

- **`nofail` cuts both ways.** A missing volume boots the guest into the image's
  empty `/home/agent` instead of emergency mode. Looks like "my files are gone";
  `findmnt /home/agent` says `/dev/vdb ext4` when it is right.
- **Nothing may be baked under `/home/agent` in the image**: it is a mountpoint,
  so image content there is shadowed. Per-user config is seeded instead.
- **Never embed a host absolute path in what the guest reads.** `CLAUDE.md`
  is a link into the image's `/opt/kata`, made in the guest at boot.
- **Moving files out**: treat everything as untrusted and pull into a **fresh,
  empty directory**, never into `~` or a repo. A hostile server naming paths
  outside the target is the scp CVE-2019-6111 class, later rsync's too. Format
  discipline: safetensors/npy/json, never unpickle a VM's output.

## The image

One image, built by `kata build-base` from `guest/` alone, never from a running
session (rejected.md). It holds the system, the NVIDIA
driver, the shell, and the tools. See guest-image.md.

## ~/.config/kata/config.sh is sourced FIRST

Every declaration in `config.sh` is `VAR="${VAR:-default}"`, so an override in
`~/.config/kata/config.sh` or the environment just wins. **A bare assignment in
`~/.config/kata/config.sh` is a silent trap**: normal use is identical, and every
*override* — the README's, and the ones tests need to point the code at a
fixture — stops working with no error: a guard test would then run against the
real path and prove nothing. `unit.sh` C1 asserts the contract. Generalises: when a
test fails, ask whether it still reaches the thing it names.

## Don't reintroduce

- **ACLs on `/dev/nvidia*` for the kata uid.** The process running as that uid is qemu after its drop, so they
  would give an escaped qemu the NVIDIA driver's ioctl surface — the ring-0 surface
  VFIO removes. `tests/host.sh` H2.
- **A storage mode** that selects between two candidate paths (rejected.md). Paths
  are config; a USB key is a value of `VM_VOLUMES_DIR`.
