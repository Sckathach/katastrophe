# docs/

The design notes, one file per subsystem: the reasoning, the traps and the rejected alternatives. Using kata is [install.md](install.md), [usage.md](usage.md) and `kata --help`; start with [threat-model.md](threat-model.md) for what it defends against. An explanation that belongs next to the code is a comment there, not repeated here.

| read before touching | file |
| --- | --- |
| anything security-shaped, or a comment citing `threat: <slug>` | [threat-model.md](threat-model.md) |
| `proxy/`, `nft/`, `net-up.sh`, the allowlist, upstream keys, pushing to GitHub | [egress.md](egress.md) |
| `vol.sh`, volumes, any path or storage flag | [storage.md](storage.md) |
| `vm.sh`, `vm-supervise.sh`, the image's sidecar, `kata status` | [sessions.md](sessions.md) |
| `guest/`, `build-base.sh` | [guest-image.md](guest-image.md) |
| `gpu-mode.sh`, anything VFIO | [gpu.md](gpu.md) |
| code and files in or out, the HF cache | [interchange.md](interchange.md) |
| `tests/`, or adding any check | [testing.md](testing.md) |
| anything that crosses a `sudo` boundary | [sudo-and-env.md](sudo-and-env.md) |
| proposing something that was already tried | [rejected.md](rejected.md) |
| "why this shape and not $OTHER_TOOL" | [related-work.md](related-work.md) |
| any qemu flag that looks removable | [vm-escape-2026-08.md](vm-escape-2026-08.md) |

[vm-escape-2026-08.md](vm-escape-2026-08.md) summarises and links an external report, because several flags in `vm.sh` exist only because of bugs named in it. Our reading of it is in [threat-model.md](threat-model.md).

**These files describe the present.** What changed and when is in git. A past mistake stays only if it stops someone from repeating it, and then as the reason for a rule. Threats have slugs, not numbers: `threat: base-poisoning` in a comment says what it is, and grep finds every place that depends on it.
