# Working in this sandbox

You are in a disposable VM. This file is the toolbox and the boundaries.

It is part of the image (`/opt/kata`, read-only): `~` only holds a link to it, and an image rebuild updates it. Do not edit it here; tell the human what should change.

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
  and `github.com` allows `clone`, `fetch`, and `push` with the credentials already set
  up, no others. This is deliberate: work must not leave through a third party.
- A 403 mentioning `kata: host mismatch` means the `Host:` header disagreed with
  the address being connected to. Don't set `Host:` by hand.
- `curl`/`pip`/`npm`/`apt` are all pre-configured for the proxy. `xh` inherits
  `HTTPS_PROXY` too.
- A service on the host itself (`NO_PROXY` covers its address), a local model for example, is reached **directly**. The human starts it; a refused connection means it is not running.
- `OPENROUTER_API_KEY` and git's password are a **sentinel**, literally `sk-kata`, not real credentials. The proxy puts the real one in on the way out. A 502 that names a variable means the human has not configured it on the host.

## Getting work out

Push a branch, never `main`, to the repository's origin over https: git's credentials are already set up for GitHub. Do not add a token of your own: the push is refused. Commit early: a VM can be deleted at any time, and only what was pushed survives a throwaway one. The GitHub API is read-only from here: the human opens the pull request.

## Tools

`claude-openrouter [-m MODEL]` (Claude Code billed to OpenRouter), `rg`, `fd`, `jq`, `uv`/`uvx`, `node`/`npm`, `gh`, `nvim`, `typst`, `just`, `hyperfine`, `mlr`.

A tool worth having in every VM belongs in the image: say so. Until then, `uv tool install X` and `~/.local/bin` persist on the volume.
