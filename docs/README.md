# docs/

The design notes, one file per subsystem: the reasoning, the incidents and the
rejected alternatives. Using kata is [install.md](install.md),
[usage.md](usage.md) and `kata --help`; start with
[threat-model.md](threat-model.md) for what it defends against. These do not
repeat the script comments: an explanation that belongs next to the code lives
there.

| read before touching | file |
| --- | --- |
| anything security-shaped, or a comment citing `threat: <slug>` | [threat-model.md](threat-model.md) |
| `proxy/`, `nft/`, `net-up.sh`, the allowlist, upstream keys | [egress.md](egress.md) |
| `vol.sh`, volumes, any path or storage flag | [storage.md](storage.md) |
| `vm.sh`, `vm-supervise.sh`, the image's sidecar, `kata status` | [sessions.md](sessions.md) |
| `guest/cloud-init/`, `build-base.sh` | [guest-image.md](guest-image.md) |
| `gpu-mode.sh`, anything VFIO | [gpu.md](gpu.md) |
| `project.sh`, `git-serve.sh`, files in/out, the HF cache | [interchange.md](interchange.md) |
| `tests/`, or adding any check | [testing.md](testing.md) |
| proposing something that was already tried | [rejected.md](rejected.md) |
| "why this shape and not $OTHER_TOOL" | [related-work.md](related-work.md) |
| any qemu flag that looks removable | [vm-escape-2026-08.md](vm-escape-2026-08.md) |

One file here points outside: [vm-escape-2026-08.md](vm-escape-2026-08.md)
summarises and links an external report, because several flags in `vm.sh` exist
only because of specific bugs named in it. Our reading of it lives in
[threat-model.md](threat-model.md).

Two conventions worth keeping:

- **A decision is annotated, never rewritten.** If you reverse one in
  `rejected.md`, add the new argument underneath; the old one is what tells the
  next person whether the reversal considered it.
- **Slugs, not numbers.** `threat: base-poisoning` in a code comment greps to
  every place that depends on it and says what it is without a lookup. The old
  `§5a`/`K.9c` numbering needed the lookup, and the lookup is exactly what went
  stale.
