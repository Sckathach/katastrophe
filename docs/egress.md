# The egress gate

Host nftables plus a TLS-terminating mitmproxy on the host. This file covers the plumbing (chains, ports, firewalls), the IPv6 trap that looks exactly like a broken allowlist, and the policy that the addon enforces.

The threats behind it are `agent-isolate`, `nft-misconfig`, `host-spoof`, `allowlist-drift`, `key-swap` and `code-out` in [threat-model.md](threat-model.md).

## Host ports the sandbox may reach (`SANDBOX_HOST_PORTS`)

By default, one: the proxy. Every host service needs a hole in **two** chains, because a drop is terminal across chains at the same hook: `filter input` (the host's own) and `agent_vm input` (ours). The list lives once, in `config.sh:SANDBOX_HOST_PORTS`, and `net-up.sh` loops over it.

`agent_isolate` gets **no** exception, and needs none. The VM's traffic arrives over the bridge carrying no uid, and qemu itself needs no network, so that table drops everything the kata uid sends.

- **`nft/agent_sandbox.nft` is not the whole policy**: the per-port accepts are not in it. Trust `kata status --rules`.
- **Adding a service** = append its port to `SANDBOX_HOST_PORTS`, bind it to `$HOST_IP`, and run `kata up` again: the rules are inserted at up time. Touch no nft file. `tests/host.sh` H5 checks the bind address.
- **A service where the agent picks the URL** (a page fetcher) must not run with host networking: it would be a read primitive into loopback, the LAN and the tailnet.
- **`inet filter` is not universal.** Under ufw or firewalld that table does not exist. `net-up.sh` then checks the host firewall instead, and prints the `sudo ufw allow in on virbr-agent` to run. It does not add it: that is your firewall, not ours. The broad allow is fine, since `agent_vm input` still ends in a drop. Symptom when it is missing: `kata up` succeeds, `kata status` is green, and the VM reaches nothing.

## The IPv6 trap: read this before debugging "the proxy is broken"

Symptom: from the sandbox, `github.com` is instant and `pypi.org` hangs forever.

**mitmproxy has no Happy Eyeballs.** It takes the addresses from `getaddrinfo(3)` and tries them *in order*, waiting out the connect timeout on each. `curl` races v4 and v6 (RFC 8305) and does not notice a dead IPv6 path. So on a host that advertises IPv6 but cannot route it, every allowed host with an AAAA record hangs and every IPv4-only host is fine.

Ten seconds to pin it, all from the host:

```bash
curl -x http://10.201.0.1:8080 http://github.com/              # 301, fast (no AAAA)
curl -x http://10.201.0.1:8080 http://pypi.org/                # hangs     (has AAAA)
curl -x http://10.201.0.1:8080 http://nonexistent.astral.sh/   # 502, fast → DNS is fine
curl -x http://10.201.0.1:8080 http://example.com/             # 403       → allowlist is fine
ping -6 -c2 2001:4860:4860::8888                               # 100% loss → there it is
```

`proxy/mitmproxy/gai.conf`, mounted at `/etc/gai.conf` in the container, makes glibc return IPv4 first, **for the proxy only**. A single `precedence` line discards glibc's whole built-in table, so the file carries the full table with one value changed. Don't trim it.

To fix the host itself, set `accept_ra=0` and `autoconf=0` on that one interface in `/etc/sysctl.d/`. Not `all.disable_ipv6=1`: tailscale uses IPv6 for its own mesh.

## Upstream API keys

The real tokens live in `~/.config/kata/env` (`$UPSTREAM_KEYS_FILE`): `KEY=value` lines, yours, 0600; `net-up.sh` refuses anything looser. The file is **parsed, not sourced**, because `source` would run a typo as root. An exported variable does not work (sudo-and-env.md). `net-up.sh` prints the **names** it loaded, never values.

They go into the mitmproxy container and nowhere else. The VM sends `$KEY_SENTINEL` (`sk-kata`) as its credential, and `addon.py` substitutes the real one on the way out: the sandbox can spend a key that it can never read.

Adding a provider is three edits, all needed: a name in `$UPSTREAM_API_KEYS` (config.sh), an entry in `UPSTREAM_KEYS` (addon.py: which host, how it carries a credential), and the host in `allowlist.py`, which runs first.

- **The swap fires only if the presented credential is literally the sentinel.** Not when one is missing, not when a real one is there. Claude Code, Codex and Gemini CLI send subscription tokens to the *same hosts* we hold API keys for: an unconditional swap would move them to metered billing silently, and booting a VM cannot catch it, because the bad case looks like success. `test_addon.py` covers it.
- **Only for a VM.** Any user of the host can connect to the proxy, so a sentinel from another address gets a 403.
- **Only over https.** The VM picks the scheme, and the key would cross the network in clear.
- `/etc/environment` in the VM sets only `OPENROUTER_API_KEY=sk-kata`, not the Anthropic, OpenAI or Gemini ones: those CLIs prefer an API key over a subscription when they see one. Export the sentinel per command for API mode.

## Pushing to GitHub

**`github.com` takes a push only with the sentinel** (`_own_push`), so it leaves with your `GITHUB_TOKEN` or not at all. Any other token could belong to whoever wants the data: with it, the agent could push your code to an attacker's repository, and it would look like normal developer traffic.

## The gate judges the destination, never the `Host:` header

mitmproxy offers `request.pretty_host`, which *prefers* the client's `Host` header. Judging that name lets one flag reach anything:

```sh
curl -x $PROXY -H 'Host: pypi.org' http://127.0.0.1:18081/
```

The proxy runs with `--network=host`, so "anything" includes host loopback, the LAN and the tailnet. `agent_isolate` cannot help, because the socket belongs to mitmproxy, not to the kata uid. A key swap that read the same field would send the real key to a host of the agent's choice.

- **Judge `request.host`, and refuse a mismatch outright.** Judging the real host is not enough: a shared origin (`*.run.app`, HF Spaces, any CDN) routes on the header, so an allowed destination plus a foreign `Host` still reaches the attacker's content. Nothing legitimate sends a mismatch here, so it is logged as `SPOOF`.
- **A monitor that reads attacker-controlled data reports the attacker's story.** With `pretty_host`, the log said `ALLOW pypi.org` for traffic to loopback: not a missing log but a confidently wrong one.
- **Normalisation is part of the control.** HTTPS clients send `Host: name:443`, so without `_host_only` every TLS request would look like a spoof, and a check with false positives gets deleted.
- **One function, two hooks.** `Egress._gate` is called from `http_connect` (refuses the tunnel before any upstream connection) and from `requestheaders` (each request inside it).

`test_addon.py` tests it offline with fake keys; `tests/gate.sh` D0–D10 tests the gate **as deployed**. Neither replaces the other (testing.md).

## Every check runs in `requestheaders`, never in `request`

`net-up.sh` streams bodies over 1 MB, because buffering a large download makes uv's 30 s read timeout fire on a slow link. For a streamed request body, mitmproxy calls `request` only after the body has gone upstream: a check there would let any large upload past the allowlist and the read-only pins. `_reject` also clears `flow.request.stream`, because mitmproxy does not answer a flow marked for streaming. `gate.sh` D10 sends 11 MB to a denied host and to a read-only one.

## Profiles and read-only pins (`allowlist.py`)

Hosts live in groups, composed into profiles, picked by `$ALLOWLIST_PROFILE` or `kata up --profile NAME`:

| profile | groups | for |
| --- | --- | --- |
| `swe` | system + dev + agents | software work without models |
| `research` | the same + models (HF, pytorch, NVIDIA) | **the default**: GPU research |
| `local` | system only (apt) | the model runs on the host; no git server either |

- **Matching is literal, not regex.** In a deny-by-default list, one unescaped dot *widens* the pattern. A leading dot means "this name and any subdomain"; anything else is exact.
- **An unknown profile refuses to load**, so mitmproxy never binds. A typo must not fall back to something permissive, nor to something empty, which would look like a broken proxy.
- **`READ_ONLY` pins the hosts that have no business receiving a body**, with a per-host escape for path suffixes. git *fetch* is a POST to `/git-upload-pack` and git *push* a POST to `/git-receive-pack`, so `github.com` allows exactly the first. `storage.googleapis.com` is the worst entry on the list (anyone's bucket) and is reads only.
- **What a pin buys**: it removes bulk upload, not the channel. A GET still carries data in its path or query, slowly and visibly.
- **The method pin is checked per request, never in `_gate`**: a tunnel's method is always `CONNECT`.
- **The provider APIs stay unpinned**: a chat completion is a POST.

**The deployed profile is read out of the gate**, not out of config.sh: the 403 body names it, and `kata status` flags a difference, because editing the config and forgetting `kata up` is otherwise invisible.

```sh
python3 proxy/mitmproxy/allowlist.py            # the default profile, annotated with the pins
python3 proxy/mitmproxy/allowlist.py research   # another one
```

The list only ever grows, and every entry is a channel out: re-justify it every month or two, and delete on "I can't remember why".
