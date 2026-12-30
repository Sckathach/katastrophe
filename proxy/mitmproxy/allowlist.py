"""Egress policy: which hosts the sandbox may reach, and what it may do to them.

Not listed = denied. Read it as an exfiltration surface: not "does the agent need
this host" but "what could a hostile agent send there". Reasoning: docs/egress.md.

    python3 allowlist.py [PROFILE]    print a profile, annotated
    python3 allowlist.py --check      fail if $KATA_ALLOWLIST_PROFILE is unknown
"""

from __future__ import annotations

import os

# A leading dot means "this name and any subdomain"; anything else is exact.
GROUPS: dict[str, tuple[str, ...]] = {
    "system": (
        ".archive.ubuntu.com",
        "security.ubuntu.com",
        "changelogs.ubuntu.com",
        "esp.ubuntu.com",
    ),
    "dev": (
        "pypi.org",
        "files.pythonhosted.org",
        "registry.npmjs.org",
        "nodejs.org",
        ".astral.sh",  # uv, and the Pythons it fetches
        "github.com",
        "api.github.com",
        "codeload.github.com",
        ".githubusercontent.com",
        "codeberg.org",
    ),
    # Agent CLIs: logins and APIs.
    "agents": (
        "api.anthropic.com",
        "console.anthropic.com",
        "platform.claude.com",
        "claude.ai",
        "auth.openai.com",
        "api.openai.com",
        "chatgpt.com",
        "generativelanguage.googleapis.com",
        "oauth2.googleapis.com",
        "accounts.google.com",
        "www.googleapis.com",
        "cloudcode-pa.googleapis.com",
        "daily-cloudcode-pa.googleapis.com",  # Gemini's eligibility check, with the next two
        "lh3.googleusercontent.com",
        "storage.googleapis.com",
        "antigravity-cli-auto-updater-974169037036.us-central1.run.app",
        "openrouter.ai",
        "pi.dev",
    ),
    "models": (
        "huggingface.co",
        ".huggingface.co",
        "cdn-lfs.hf.co",
        "cdn-lfs-us-1.hf.co",
        "us.aws.cdn.hf.co",
        "cas-server.xethub.hf.co",
        "cas-bridge.xethub.hf.co",
        "transfer.xethub.hf.co",
        "download.pytorch.org",
        "developer.download.nvidia.com",
    ),
}

PROFILES: dict[str, tuple[str, ...]] = {
    "swe": ("system", "dev", "agents"),
    "research": ("system", "dev", "agents", "models"),
    "local": ("system",),  # the model runs on the host, outside this list
}
DEFAULT_PROFILE = "swe"  # for this script and the tests; net-up.sh always passes one

SAFE_METHODS = frozenset({"GET", "HEAD", "OPTIONS"})

# Hosts that accept safe methods only, and the path suffixes that are exempt.
# Not in this table = any method.
READ_ONLY: dict[str, tuple[str, ...]] = {
    ".archive.ubuntu.com": (),
    "security.ubuntu.com": (),
    "changelogs.ubuntu.com": (),
    "pypi.org": (),
    "files.pythonhosted.org": (),
    "registry.npmjs.org": (),
    "nodejs.org": (),
    ".astral.sh": (),
    "codeload.github.com": (),
    ".githubusercontent.com": (),
    "cdn-lfs.hf.co": (),
    "cdn-lfs-us-1.hf.co": (),
    "us.aws.cdn.hf.co": (),
    "download.pytorch.org": (),
    "developer.download.nvidia.com": (),
    "pi.dev": (),
    "storage.googleapis.com": (),  # anyone's bucket: the worst entry on the list
    "lh3.googleusercontent.com": (),
    "antigravity-cli-auto-updater-974169037036.us-central1.run.app": (),
    # git fetch. A push is /git-receive-pack: addon.py lets it through to
    # github.com with your GITHUB_TOKEN only.
    "github.com": ("/git-upload-pack",),
    "codeberg.org": ("/git-upload-pack",),
    "api.github.com": (),  # gists, issues and comments are ways out too
}

# Fail loudly: a typo must not select something permissive, nor something empty.
PROFILE = (os.environ.get("KATA_ALLOWLIST_PROFILE") or "").strip() or DEFAULT_PROFILE
if PROFILE not in PROFILES:
    raise SystemExit(
        f"kata allowlist: unknown profile {PROFILE!r}; "
        f"known profiles: {' '.join(PROFILES)}"
    )


def hosts(profile: str | None = None) -> tuple[str, ...]:
    """Every entry in `profile` (default: the active one)."""
    return tuple(h for g in PROFILES[profile or PROFILE] for h in GROUPS[g])


_ACTIVE = frozenset(hosts())


def _match(host: str, entries) -> str | None:
    """The entry matching `host`, or None."""
    if host in entries:
        return host
    for e in entries:
        if e[0] == "." and (host.endswith(e) or host == e[1:]):
            return e
    return None


def _norm(host: str) -> str:
    return host.strip().lower().rstrip(".")


def allowed(host: str) -> bool:
    """True iff `host` is in the active profile."""
    return _match(_norm(host), _ACTIVE) is not None


def method_allowed(host: str, method: str, path: str) -> bool:
    """False iff `host` is read-only and this is a write to it."""
    entry = _match(_norm(host), READ_ONLY)
    if entry is None or method.upper() in SAFE_METHODS:
        return True
    bare = path.partition("?")[0]
    return any(bare.endswith(s) for s in READ_ONLY[entry])


if __name__ == "__main__":
    import sys

    argv = sys.argv[1:]
    if argv and argv[0] == "--check":  # importing already validated the profile
        print(f"allowlist profile '{PROFILE}' ok ({len(_ACTIVE)} hosts)")
        raise SystemExit(0)

    want = argv[0] if argv else PROFILE
    if want not in PROFILES:
        raise SystemExit(f"unknown profile {want!r}; known: {' '.join(PROFILES)}")
    print(f"profile {want}  ({'active' if want == PROFILE else 'inactive'})")
    for group in PROFILES[want]:
        print(f"\n  [{group}]")
        for h in GROUPS[group]:
            pinned = _match(h, READ_ONLY)
            note = "any method" if pinned is None else " + ".join(("read-only", *READ_ONLY[pinned]))
            if h == "github.com":
                note += " + push with GITHUB_TOKEN"
            print(f"    {h:<62} {note}")
    skipped = [g for g in GROUPS if g not in PROFILES[want]]
    if skipped:
        print(f"\n  not in this profile: {' '.join(skipped)}")
