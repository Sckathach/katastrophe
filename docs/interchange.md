# Code and files, in and out

**Trust flows one way.** Code and data may go you → sandbox freely. Anything the agent wrote is read and reviewed, never _executed or deserialised_ as the host user: a model pickle, a `trust_remote_code=True` repo, a `Makefile` or a `pip install -e .` all run arbitrary code as whoever loads them (`threat: one-way-trust`).

## Code: a branch on a git server

The VM clones and pushes to GitHub over HTTPS, through the proxy, with git's credentials already set up. The token is `GITHUB_TOKEN` in `~/.config/kata/env`, and the gate lets a push through with that token only. git objects are data, so `git fetch` runs nothing; checking out and building does.

- **The VM never holds the token.** git's credential helper in the image answers with the sentinel, and the proxy swaps it (egress.md).
- **Give the token as little as possible.** A fine-grained token, limited to the repositories agents work on, with *Contents: read and write* and nothing else. An agent can push to every repository the token covers.
- **Protect `main` on the server.** The gate sees "a push", not which branch: only the server can refuse a push to `main` or a rewritten history.
- **Opening the pull request is yours to do**: `api.github.com` is read-only for the VMs.
- The `local` profile allows no git server at all: there, code comes out over ssh, like files.

## Files: over ssh, out into an empty directory

There is no shared directory. The README's `Host kata` entry makes `scp`, `rsync` and `ssh kata CMD` work with kata's options.

```bash
scp weights.safetensors kata:data/              # in: trusted → sandbox, fine
rsync -a dataset/ kata:data/dataset/
mkdir ~/from-vm-$(date +%F) && scp -r kata:results ~/from-vm-$(date +%F)/   # out
```

**Out is the dangerous direction**: a **fresh, empty directory** every time, never `~` or a repo, because a hostile server can name paths outside the target (CVE-2019-6111 in scp, later rsync). OpenSSH's scp now runs over SFTP, which closes that hole itself. Treat the files as untrusted: safetensors, npy, json; never unpickle, never run. **Never mount a volume on the host** to get at a file (`threat: base-poisoning`).

## The HuggingFace cache

It is the volume's `~/.cache/huggingface`: no `HF_HOME`, no flag, downloaded through the proxy (the `research` profile allows HF), kept for the volume's life. A malicious pickle there runs as the agent, inside the sandbox. **Never load that cache from the host.** `.safetensors` weights carry no code, but `config.json`, tokenizers and `trust_remote_code` files still do.

The host's cache stays the host's. To hand the VM a model you already have, `scp` it in; why there is no shared cache is in rejected.md.
