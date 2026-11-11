# Sharing work with the agent

Projects, the git daemon, files in and out, and the HuggingFace cache. The governing rule — `threat: git-interchange` — is that trust flows one
way: you → sandbox freely, sandbox → you as reviewable data only.

## Trust flows one way

The governing rule: **trust flows one way.** Code/data may flow trusted →
sandbox freely; the reverse (anything the agent wrote)
must never be _executed or deserialized_ as the host user. A model pickle, a
`trust_remote_code=True` repo, even a `pip install -e .` of an agent-authored
tree all run arbitrary code as whoever loads them. So:

- **`user → agent`**: fine. You feed your own code/models to the sandbox.
- **`agent → user`**: inspect/read only. The single sanctioned return
  channel is `git fetch` — git objects are data, not executed. Never carry an
  agent-produced artifact back by running it.

### Project round-trip (git daemon on the bridge)

**Wrapped by `kata project` (repos) + `kata git` (daemon).** The one-command path:

```bash
kata git up                            # git daemon on git://$HOST_IP:$GIT_PORT, runs as YOU
kata project add  <host-repo> [name]   # both bare repos in shared-storage/src/, wire remotes
kata project push <name>               # (in your checkout) push your branch → ingress
kata project pull <name>               # (in your checkout) fetch the sandbox's pushes
                                       # into refs/remotes/agent/* — review, never run
kata project list / kata git status
```

Topology (2026-07-28, replaces the cp/bundle dance): **two you-owned bare repos**
in `shared-storage/src/` — `<name>.git` (ingress) and `<name>-agent.git`
(egress) — served by `git daemon --base-path=$SHARED_SRC_DIR`. In the guest it's
one remote with a split url/pushurl, so `git pull` reads your branches and
`git push` writes the egress repo.

Things that are load-bearing and easy to break:

- **The r/w split is git's own per-repo service config, not a hook.** Only the
  egress repo sets `daemon.receivepack=true`; `git daemon` disables receive-pack
  globally and allows per-repo override by default. A push to `<name>.git` dies
  with `service not enabled` **before** any object is written. Don't "simplify"
  this into one repo with a pre-receive hook.
- **The `-agent` suffix is REFUSED on your project name, not required** — a
  recurring misreading of the README's "only the `-agent` repo accepts pushes",
  which describes the egress bare repo. `project.sh` rejects `*-agent` / `*.git`
  as a project name because it needs `<name>-agent.git` for the egress half.
  Any other name is fine, and the source repo may live in your home (`project
add` clones as you).
- **The egress repo is append-only** (`receive.denyDeletes` +
  `receive.denyNonFastForwards`, added 2026-08-02). This is *not* branch
  protection — your branches were never reachable, since the agent pushes into a
  separate repo and `project pull` only writes `refs/remotes/agent/*`. It
  protects the **review trail**: without it the agent can rewrite or drop history
  you already fetched and read, so a second `project pull` disagrees with the
  first for no visible reason. Repos created before that date need the two
  `git -C <name>-agent.git config …` lines backfilled by hand.
- **Never pass `--export-all`.** Repos opt in via `git-daemon-export-ok`, so a
  stray repo under `$SHARED_SRC_DIR` isn't exposed.
- **The daemon runs as you, not root** — it binds an unprivileged port and must
  write repos you own. `kata git` therefore never wraps in sudo. Consequence:
  the pidfile is under *your* `XDG_RUNTIME_DIR`, which root-side scripts
  (net-down.sh) can't see — they check the port binding instead.
- **The egress repo is a bare clone of the ingress, not `git init --bare`.**
  Shared history ⇒ the agent's first push is a delta; from an empty repo it
  would be a full re-upload that `receive.maxInputSize` (256M) may reject.
  Not `--shared`/alternates either: that couples the two repos' gc lifetimes.
- **There is no host-side agent worktree** (deleted 2026-09-25). `sudo -u agent`
  is a host shell as uid 1001, outside the VM — the uid `agent_isolate` exists
  to contain. The agent is only ever the agent inside the VM.

Threat write-up: `threat: git-interchange`. G4 is checked by `tests/host.sh`;
G1–G3, G5 and G6 need a guest and live in `tests/MANUAL.md`.

### Files: in over ssh, out into an empty directory

Everything that is not code goes through ssh — there is no shared directory
(virtiofs was removed, `threat: virtiofsd-root`). README's `Host kata` entry
makes `scp`/`rsync`/`ssh kata cmd` work with kata's options; `kata ssh` is the
same thing with a shell.

```bash
scp weights.safetensors kata:data/              # in: trusted → sandbox, fine
rsync -a dataset/ kata:data/dataset/
mkdir ~/from-vm-$(date +%F) && scp -r kata:results ~/from-vm-$(date +%F)/   # out
```

**Out is the dangerous direction**, so: a **fresh, empty directory** every
time, never `~` or a repo (a hostile server naming paths outside the target is
the scp CVE-2019-6111 class, later rsync's); treat the files as untrusted
(safetensors/npy/json; never unpickle, never run). Modern OpenSSH's scp runs
over SFTP, which closes the filename-trust hole itself. **Never mount a volume
on the host** to get at a file (`threat: base-poisoning`).

### HuggingFace cache

**The sandbox's cache is the volume's `~/.cache/huggingface`** (2026-11-02): no
`HF_HOME`, no flag, downloaded through the proxy (`research` allowlists HF),
persistent for the volume's life. Malicious pickles there execute as the agent,
inside the sandbox → contained. **Never load it from the host.**

**The host's cache stays the host's** (llama.cpp GGUFs, mostly). A read-only
cache image shared between the two was built and reverted (rejected.md): an
image that is also the host's live cache costs a mount/umount on every switch,
for a small overlap. To hand the guest a model you already have, `scp` it in.

`.safetensors` weights carry no code — but `config.json`, tokenizers and
`trust_remote_code` `.py` still execute, so "safetensors only" is not a reason
to load the guest's cache on the host.
