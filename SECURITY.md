# Security

## Reporting a vulnerability

This is a **personal research project**, not a hosted service or a product —
it has not been independently audited, and there is no bug bounty.

If you find a security issue (especially a sandbox escape out of the VM, or a
way past the egress gate), please report it:

- For non-sensitive issues: open a GitHub issue.
- For anything that shouldn't be public yet: use GitHub's **private
  vulnerability reporting** (Security tab → "Report a vulnerability"), which
  opens a private advisory with the maintainer.

Response is best-effort, I'm a student doing topology analysis :)

## Supported versions

A single rolling `main`. There are no release branches or backports — run the
latest `main`, and re-run `kata status` (plus `utils/audit-egress.sh` inside
the sandbox) after any kernel, podman, qemu, or driver upgrade.

## Threat model

The full inventory — trust boundaries, where an escape lands and what still
fences it there, and every accepted trade-off — is
**[`docs/threat-model.md`](docs/threat-model.md)**. Each entry has a
slug that the code cites in comments (`threat: base-poisoning`), so grepping a
slug finds every place that depends on it.

Each one also names where it is checked. `kata test` runs what a host can prove
on its own; [`tests/MANUAL.md`](tests/MANUAL.md) is the remainder, which needs a
running guest, a second machine or a reboot. The rule both follow: **an
invariant with no runnable check is a claim.**
