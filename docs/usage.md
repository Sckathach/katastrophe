# Using it

Everyday use, after [install.md](install.md).

## The home volume

The agent's home is a **volume**: a raw ext4 disk image the guest mounts as `/home/agent`. `~/.claude`, venvs, `~/.cache/huggingface`, `~/.npm-global` and every checkout persist across sessions with no configuration, while `/` stays a throwaway overlay that is deleted at poweroff. That is also the security shape: the agent writes to exactly one thing, its own disk; the host never mounts it, and work comes back over git — never by running what it produced.

```bash
kata vol new main            # create + format + seed (VM_VOLUME_SIZE, 400G sparse)
kata vol ls                  # size, used, which one is attached
kata vol grow main 600G      # detached only; the guest grows its fs at next boot
kata vm --ssh --vol other    # attach another one (default: VM_VOLUME=main)
kata vol rm other            # gone for good
```

A volume is `$VM_VOLUMES_DIR/NAME.raw` (root, 0600): a sparse file that costs only what is written, attached to the guest as a second disk and mounted there by its label. It is formatted and seeded on the host **without being mounted** (`mkfs.ext4 -d`), and the host never mounts it afterwards: everything in it is guest-written. Logins (Claude, HF) happen once per volume; deleting a volume does not revoke them server-side, so revoke old sessions in the account settings now and then.

## Files in and out

Over ssh. Add this to your **host** `~/.ssh/config` and `scp`, `rsync` and
`ssh kata CMD` all work with kata's options (`kata ssh` is the same, with a
shell):

```
Host kata kata-sh
    HostName 10.201.0.10
    User agent
    IdentityFile ~/.ssh/kata
    IdentitiesOnly yes
    UserKnownHostsFile /dev/null
    StrictHostKeyChecking no
    LogLevel ERROR
    ForwardAgent no

Host kata-sh
    RequestTTY yes
    RemoteCommand export TERM=xterm-256color COLORTERM=truecolor; exec zsh -l
```

No host-key checking because the guest gets a fresh key every session on a
private bridge; `ForwardAgent no` because forwarding would hand the sandbox your
keys. `kata-sh` is the interactive shell: a `RemoteCommand` breaks
`scp`/`rsync`/`ssh kata CMD`, so it gets its own name.

> [!IMPORTANT]
> **Pull files out into a fresh, empty directory, and treat them as untrusted.**
> In (`scp FILE kata:PATH`) is the trusted direction. Out, a hostile server can
> name paths outside your target (the scp CVE-2019-6111 class, later rsync's),
> so never pull into `~` or a repo: `mkdir ~/from-vm-$(date +%F)` first. Keep to
> data formats (safetensors, npy, json); never unpickle or run what comes out.

Everyday commands, all on the **host** (`kata` for commands and copies,
`kata-sh` for a shell):

```bash
ssh kata-sh                             # a shell (same as kata ssh)
ssh kata nvidia-smi                     # run one command, print its output, exit
ssh kata 'cd proj && git log -3'        # several: quote them, or the host's shell runs the rest
ssh kata bash -s < utils/audit-egress.sh   # run a HOST script inside the guest; nothing is copied
ssh kata bash -s -- --flag < script.sh  #   the same, with arguments for the script

scp model.safetensors kata:data/        # copy a file in (into ~/data/)
rsync -a --info=progress2 dataset/ kata:data/dataset/   # copy a dir in, resumable;
                                        #   trailing / = the contents, not the dir itself

mkdir ~/from-vm-$(date +%F) && cd ~/from-vm-$(date +%F)   # out: a fresh, empty dir first
scp kata:proj/results.json .            # then pull into it
rsync -a kata:proj/runs/ runs/

ssh kata 'nohup python train.py > train.log 2>&1 < /dev/null &'   # outlives the session
ssh kata tail -f train.log              # watch it; Ctrl-C ends the watch, not the job

ssh -N -L 6006:localhost:6006 kata      # guest's port 6006 at http://localhost:6006 (TensorBoard)

ssh kata 'nohup marimo edit --headless --port 2718 nb.py > marimo.log 2>&1 < /dev/null &'
ssh kata grep -m1 access_token marimo.log   # the URL to open, with its token
ssh -N -L 2718:localhost:2718 kata      # then open that URL on the host
```

Closing an ssh session never stops the VM, but it does kill what ran in the
foreground: hence `nohup … &`, with all three of stdin/stdout/stderr redirected,
or ssh waits for the job to finish. A forwarded port shows you a page the agent
controls, in your own browser: fine for TensorBoard or marimo, but don't log in
anywhere through it. Cookies are not scoped by port, so the page can read any
non-`HttpOnly` cookie another `localhost` server set; a separate browser profile
for forwarded ports avoids that.

## Projects

Move a project in and out **only over git** (objects are data, never executed):

```bash
kata git up                          # git daemon on the bridge (runs as you)
kata project add  ~/code/myproj      # ingress (fetch-only) + egress (push) bare repos
kata project push myproj             # (in your checkout) update the sandbox's copy
kata project pull myproj             # fetch the sandbox's work into refs/agent/* — review, never run
```

Inside the sandbox that is plain `git clone git://10.201.0.1:9418/myproj.git`,
then `git pull` / `git push` — the daemon serves the ingress repo fetch-only and
only the `-agent` repo accepts pushes.

**Local search** (a searxng instance on the host, reached the same way as the
git daemon) is not implemented in this public version.
