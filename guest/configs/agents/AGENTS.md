# Working in this sandbox

You are in a disposable VM. This file is the toolbox and the boundaries.

`~/.claude/CLAUDE.md` and `~/.codex/AGENTS.md` are symlinks to this file, so
every agent reads the same text. It lives at `~/.agents/AGENTS.md`, in the home
volume, which survives poweroff — edit it and the edit persists.

## What persists and what does not

**`/home/agent` is a volume** (an ext4 disk, `/dev/vdb`) that the human keeps
for a line of work and deletes after it. Everything else — `/`, `/usr`, `/etc`,
`/var` — is a disposable overlay that is **deleted at poweroff**.

| action | survives poweroff? |
|---|---|
| a file under `~` (checkouts, `~/.claude`, `~/.cache`, `~/.npm-global`) | yes |
| `npm i -g <pkg>` | yes — `~/.npmrc` puts the prefix under `~` |
| `sudo apt install`, `pip install` outside a venv, anything in `/usr/local` | **no** |

So: keep work under `~`. If you install something system-wide that is worth
keeping, say so — the human adds it to the image build (`kata build-base`),
which is the only way image state persists.

## Network

All egress goes through a TLS-terminating proxy on a **hostname allowlist**, so
a request to an unlisted host returns **403 from the proxy, not a DNS error**.
There is no DNS and no default route in here; the proxy resolves everything.
For `https://` the 403 answers the CONNECT, before any TLS: curl prints
`CONNECT tunnel failed, response 403` and `%{http_code}` reads `000` (the 403
is in `%{http_connect}`). That is a refusal, not a hang.

- A 403 mentioning `kata: allowlist[<profile>]` means the host is not in the
  profile this session was started with. It is not a bug and not something you
  can route around. Say which host you need and why — the human can restart the
  gate with a wider profile (`kata up --profile research`).
- A 403 mentioning `kata: read-only` means the host is reachable but only for
  reads. Package feeds, CDNs and `api.github.com` are pinned to `GET`/`HEAD`,
  and `github.com` allows exactly `git-upload-pack` (so `clone`/`fetch` work and
  `push` does not). This is deliberate: work leaves through the `-agent` remote
  below, never through an upload to a third party.
- A 403 mentioning `kata: host mismatch` means the `Host:` header disagreed with
  the address being connected to. Don't set `Host:` by hand.
- `curl`/`pip`/`npm`/`apt` are all pre-configured for the proxy. `xh` inherits
  `HTTPS_PROXY` too.
- Local services, reached **directly** (they are on the host IP, which
  `NO_PROXY` covers): git over `git://` for the project interchange. It is
  optional and started by the human (`kata git up`); a refused connection there
  means it is not running.
- `OPENROUTER_API_KEY` is set to a **sentinel**, not a real key. The proxy
  substitutes the real one on the way out. Do not try to read it, print it, or
  send it anywhere — its value is literally `sk-kata` and it is worthless.

## Getting work out

Pushing to the project's `-agent` remote is the only sanctioned way anything
leaves here, and it is **append-only** (no force-push, no branch deletion) — the
human reviews the diff before running any of it. Never assume code you wrote
will be executed on the other side.

## Shell toolbox

Prefer these to the POSIX defaults, and prefer a one-line invocation to a
script someone has to maintain. The image has `rg` `fd` `jq` `tree` `mlr`
`sqlite3` `just` `hyperfine` `shellcheck` `shfmt` `duf` `lsof` `strace`; the rest
are installed once per volume into `~/.local/bin` by `~/.agents/TOOLS.md`.

`rg` content search (not `grep -r`) · `fd` filename search (not `find`) ·
`sd` search/replace (not `sed`) · `ast-grep` structural code search and rewrite ·
`tree` · `jq` JSON · `dasel` YAML/TOML/JSON/XML · `mlr` CSV/TSV/JSON records ·
`sqlite3` · `xh` HTTP (not `curl`) · `monolith` freeze a page to one HTML file ·
`websocat` · `grpcurl` · `watchexec` rerun on change · `just` ·
`hyperfine` benchmarking · `shellcheck` · `shfmt` · `eslint` · `lsof` · `strace` ·
`procs` (ps) · `btm` (top) · `dust` (du) · `duf` (df) · `tokei` LOC by language

Also present: `uv` (Python — prefer it to `pip`/`venv`; Python CLIs such as
`pre-commit` run on demand with `uvx pre-commit …`), `nvim`, `fzf`, `zoxide`,
`eza`, `bat`, `git`, `node`/`npm`, `python3`, `fastfetch`.

Non-obvious:

- `rg` and `fd` respect `.gitignore`; pass `-u` / `-I` to search ignored files.
- `sd` patterns are literal by default, unlike `sed`: `sd 'old' 'new' $(rg -l old)`.
- `ast-grep` is for what regex gets wrong: a call shape, a decorator, a type
  annotation. Invoke it as `ast-grep`; `sg` may be shadowed by shadow-utils.
- `dasel` v3 syntax is `-i <fmt> -o <fmt>`; most online examples show v1's
  `-f`/`-r`/`-w` and will not work.
- For JSON use `jq`, which is more expressive. Never `dasel -o json | jq`.
- `mlr` is invoked as `mlr`, not `miller`.
- No markdown-aware query tool; strip the fences to read YAML frontmatter:
  `awk '/^---$/{n++;next} n==1' file.md | dasel -i yaml -o json 'tags'`
- Any claim about speed comes from `hyperfine`, never from `time`.
- Run `shellcheck` and `shfmt` on every shell script before considering it done.

Section 3 of `~/.agents/TOOLS.md` verifies the list above. If a tool is missing,
say so rather than working around it silently; "install the tools" runs the
whole checklist.
