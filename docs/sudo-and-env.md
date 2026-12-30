# The rule: `sudo` silently eats your exported variables

> **Anything you `export` in your shell is gone by the time a `sudo`'d script reads it.** sudo's `env_reset` strips the environment before the command starts. Nothing errors: the variable is empty, and whatever depended on it fails later, somewhere else, for a reason that names the wrong thing.

It is worse than a normal bug because the setup looks like it worked. `kata up` runs `sudo net-up.sh`; an `$ANTHROPIC_API_KEY` exported in your shell never arrives, the proxy comes up healthy, and the first request to the provider is a 401.

| the value is | put it |
| --- | --- |
| a **secret** | in a `0600` file that the script parses (`~/.config/kata/env`) |
| not a secret | on the command line: `sudo env VAR=… script` |

`env` is just a binary that the elevated shell runs, so no sudoers policy is involved. Never `sudo -E`: it depends on the host's `setenv` policy, so it makes the bug machine-specific instead of fixing it.

**Corollary: `sudo` inside an already-root process rewrites `SUDO_USER` to `root`.** Every script derives `$HOST_USER` from `SUDO_USER`, so after a nested sudo it is `root`, and the failure shows up somewhere else (files handed back to the wrong owner, "owned by 'you', expected 'root'"). If you are already root, call the script directly and pass what it needs (`env HOST_USER=… script`). `vm-supervise.sh` exports `HOST_USER` for the same reason: a detached process has no `SUDO_USER` at all.
