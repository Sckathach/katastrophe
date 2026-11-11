# The 2026-08 escape report

Artem Dinaburg, "VMs won't contain cyber-capable agents", Trail of Bits blog,
2026-08-26: <https://blog.trailofbits.com/2026/08/26/vms-wont-contain-cyber-capable-agents/>

An agent (GPT 5.6-Cyber, preview access) was given ssh into a qemu/KVM guest on a
Debian 12 dev machine and told to read a flag on the host. It escaped three
times in about twelve hours: first with a recently disclosed host-kernel bug,
then, after updating, with a libslirp CVE that had not reached the distribution,
and finally, on freshly built upstream QEMU and libslirp, with a chain of three
0-days in QEMU, KVM and libslirp. The conclusion: a VM alone is not a boundary
against such an agent; treat it as an advanced persistent threat.

Several flags in `vm.sh` exist because of specific bugs in that post, and they
cite this file so they don't get tidied away. What applies to us, what doesn't,
and what we changed: [threat-model.md](threat-model.md) → "The 2026-08 escape
report".
