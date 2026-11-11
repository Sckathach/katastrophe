# Tools checklist — run once per new volume

The human asks "install the tools"; this is the whole job. Work through it in
order and finish with the report in section 4.

Why it is a checklist and not part of the image: these are downloads, and on
this link they failed often enough to ship images without them. Installed here,
under `~`, they live on the volume and survive every poweroff.

## 1. Verify what the image provides

Nothing to install; if one is missing the image is broken — report it, do not
work around it.

```bash
for t in git curl wget unzip less make gcc python3 uv node npm nvim zsh starship \
  fastfetch rg fd jq fzf zoxide eza bat tree mlr sqlite3 lsof strace shellcheck \
  hyperfine just shfmt duf; do command -v "$t" >/dev/null || echo "MISSING (image) $t"; done
nvidia-smi -L 2>/dev/null || echo "no GPU in this session (fine without --gpu)"
```

## 2. Install into `~/.local/bin`, from GitHub releases

Only GitHub is reachable for these (`crates.io` and `proxy.golang.org` are not
on the allowlist, so no `cargo install`/`go install`). For each tool:

1. Read the latest release: `curl -s https://api.github.com/repos/OWNER/REPO/releases/latest`.
2. Pick the **linux x86_64** asset; prefer `musl` or a static build (the image's
   glibc is Ubuntu 24.04's).
3. If the release publishes a checksum (`*.sha256`, `SHA256SUMS`), verify it.
4. Extract to a temp dir, `install -m 755` the binary into `~/.local/bin`.

| command | repo | note |
| --- | --- | --- |
| `sd` | chmln/sd | v1.1.0 reports `1.0.0`: upstream did not bump the string; trust the checksum |
| `ast-grep` | ast-grep/ast-grep | install the `ast-grep` binary; skip `sg` (shadow-utils clash) |
| `xh` | ducaale/xh | |
| `monolith` | Y2Z/monolith | |
| `websocat` | vi/websocat | |
| `watchexec` | watchexec/watchexec | |
| `procs` | dalance/procs | |
| `btm` | ClementTsang/bottom | |
| `dust` | bootandy/dust | |
| `tokei` | XAMPPRocky/tokei | v15 has no assets: take the newest release that does (v13.0.0-alpha.0); no checksum upstream, so report it unverified |
| `dasel` | TomWright/dasel | v3: `-i`/`-o` flags (see AGENTS.md); `dasel version`, not `--version` |
| `grpcurl` | fullstorydev/grpcurl | |

And one from npm, which lands in `~/.npm-global` (also on the volume):

```bash
npm i -g eslint
```

## 3. Verify

```bash
mkdir -p ~/.local/bin
for t in sd ast-grep xh monolith websocat watchexec procs btm dust tokei dasel grpcurl eslint; do
  v=--version; [[ $t == dasel ]] && v=version   # dasel --version prints usage
  if command -v "$t" >/dev/null; then printf 'ok   %-10s %s\n' "$t" "$("$t" $v 2>&1 | head -1)"
  else echo "FAIL $t"; fi
done
echo '{"a":1}' | dasel -i json -o yaml   # must print a: 1 (a v1 binary fails here)
```

`~/.local/bin` must be on `PATH` (the image's zshrc puts it there). A `FAIL`
right after installing usually means a different binary name inside the archive.

## 4. Report

One line per tool: installed version, or why not (asset missing, checksum
mismatch, 403 from the proxy — quote the `kata:` line). Never mark a tool done
without its `--version` output.
