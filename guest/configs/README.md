`guest/configs/` — config for the guest, split by where it has to live.

- **System-wide files are baked into the image.** `scripts/build-base.sh`
  embeds them (base64) into `guest/cloud-init/user-data`, and they land under
  `/etc` on the single provisioning boot.
- **Per-user dotfiles are seeded into each new volume** by `kata vol new`
  (`mkfs.ext4 -d`, so the host never mounts the volume). They cannot be baked
  in: `/home/agent` is the volume's mountpoint, which shadows the image.

```
configs/
├── starship.toml              → /etc/starship.toml  (image; STARSHIP_CONFIG)
├── zsh/zshrc                  → ~/.zshrc                 (seeded)
├── npm/npmrc                  → ~/.npmrc                 (seeded)
├── fastfetch/config.jsonc     → ~/.config/fastfetch/     (seeded)
├── fastfetch/logo.ans         → ditto (raw ANSI — hence base64 when embedded)
├── fastfetch/word.txt         → ditto (cat'd by zshrc above fastfetch)
├── agents/AGENTS.md           → ~/.agents/AGENTS.md      (seeded; CLAUDE.md, codex link to it)
├── agents/TOOLS.md            → ~/.agents/TOOLS.md       (seeded; the per-volume tool checklist)
└── mitm-ca.pem                (gitignored; per-deployment proxy CA)
```

Seeding happens once. To update a file in an existing volume, copy it over:
`scp guest/configs/agents/AGENTS.md kata:.agents/` (the `Host kata` entry is in
README.md).
