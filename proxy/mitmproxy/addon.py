"""Egress addon for the host-side mitmproxy: allowlist + upstream key swap.

It sees the decrypted request, http:// and https:// alike. Two jobs, in order:

1. POLICY (allowlist.py). The host we judge must be the host we connect to:
   `request.host`, never `request.pretty_host`, which prefers the client's Host
   header. A header that disagrees with the destination is refused.
   Checks run in `requestheaders`, NEVER in `request`: a streamed body has
   already gone upstream when `request` fires.

2. KEY SWAP. The guest sends a sentinel, we put the real key in its place. ONLY
   the exact sentinel is replaced: Claude Code, Codex and Gemini CLI send their
   subscription tokens to these same hosts, and overwriting one would move that
   session to metered billing, silently.

Reasoning: docs/egress.md. Tests: test_addon.py (offline), tests/gate.sh (live).
"""

from __future__ import annotations

import base64
import binascii
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from allowlist import PROFILE, allowed, method_allowed  # noqa: E402  (path tweak first)
from mitmproxy import ctx, http  # noqa: E402

# What the guest sends in place of a real key. Not a secret — it is a marker,
# and it is safe in /etc/environment inside the guest. net-up.sh passes the same
# value to this container so the two halves can never drift.
SENTINEL = os.environ.get("KATA_KEY_SENTINEL") or "sk-kata"

# The bridge address, ours. Everything else on its /24 is a VM, and agent_l2
# makes sure a VM cannot pose as another address.
HOST_IP = os.environ.get("KATA_HOST_IP") or "10.201.0.1"

# host -> (env var holding the real key, how that provider carries a credential)
#
#   bearer     Authorization: Bearer <key>   — OpenAI-compatible, OpenRouter
#   x-api-key  Anthropic's own header
#   x-goog     Google's x-goog-api-key header, or a ?key= query parameter
#   git        Authorization: token <key>, or Basic with the key as password
#
# A new provider also needs its name in $UPSTREAM_API_KEYS (config.sh) and its host
# in allowlist.py.
UPSTREAM_KEYS: dict[str, tuple[str, str]] = {
    "openrouter.ai": ("OPENROUTER_API_KEY", "bearer"),
    "api.openai.com": ("OPENAI_API_KEY", "bearer"),
    "api.anthropic.com": ("ANTHROPIC_API_KEY", "x-api-key"),
    "generativelanguage.googleapis.com": ("GEMINI_API_KEY", "x-goog"),
    "github.com": ("GITHUB_TOKEN", "git"),
}


def _host_only(authority: str | None) -> str:
    """Bare hostname: no port, no case, no root dot. Without it every TLS request,
    whose Host carries a port, would look like a spoof."""
    if not authority:
        return ""
    a = authority.strip().lower().rstrip(".")
    if a.startswith("["):  # IPv6 literal: [::1]:8080
        a = a.partition("]")[0].lstrip("[")
    elif ":" in a:
        a = a.partition(":")[0]
    return a


def _basic(auth: str) -> tuple[str, str] | None:
    """(user, password) of a Basic Authorization header, or None."""
    scheme, _, blob = auth.partition(" ")
    if scheme.lower() != "basic":
        return None
    try:
        user, sep, password = base64.b64decode(blob, validate=True).decode().partition(":")
    except (binascii.Error, UnicodeDecodeError):
        return None
    return (user, password) if sep else None


def _presented(flow: http.HTTPFlow, style: str) -> str | None:
    """The credential the client actually sent, or None."""
    h = flow.request.headers
    if style == "bearer":
        auth = h.get("Authorization", "")
        return auth[len("Bearer ") :] if auth.startswith("Bearer ") else None
    if style == "x-api-key":
        return h.get("x-api-key")
    if style == "git":
        auth = h.get("Authorization", "")
        basic = _basic(auth)
        if basic:
            return basic[1]
        return auth[len("token ") :] if auth.startswith("token ") else None
    if style == "x-goog":
        return h.get("x-goog-api-key") or flow.request.query.get("key")
    return None


def _install(flow: http.HTTPFlow, style: str, key: str) -> None:
    """Put the real key where the client put the sentinel."""
    h = flow.request.headers
    if style == "bearer":
        h["Authorization"] = f"Bearer {key}"
    elif style == "x-api-key":
        h["x-api-key"] = key
    elif style == "git":
        basic = _basic(h.get("Authorization", ""))
        if basic:
            blob = base64.b64encode(f"{basic[0]}:{key}".encode()).decode()
            h["Authorization"] = f"Basic {blob}"
        else:
            h["Authorization"] = f"token {key}"
    elif style == "x-goog":
        # Where it came from, or the sentinel stays in the URL.
        if h.get("x-goog-api-key"):
            h["x-goog-api-key"] = key
        else:
            flow.request.query["key"] = key


def _from_vm(flow: http.HTTPFlow) -> bool:
    ip = flow.client_conn.peername[0]
    return ip != HOST_IP and ip.rpartition(".")[0] == HOST_IP.rpartition(".")[0]


def _own_push(flow: http.HTTPFlow, host: str, path: str) -> bool:
    """A git push to github.com with the sentinel, so it leaves with our token or not
    at all. Any other credential could belong to whoever wants the data."""
    return (
        host == "github.com"
        and path.partition("?")[0].endswith("/git-receive-pack")
        and _presented(flow, "git") == SENTINEL
    )


def _reject(flow: http.HTTPFlow, status: int, msg: str) -> None:
    # mitmproxy refuses a response on a flow marked for streaming; the body is
    # read and dropped instead.
    flow.request.stream = False
    flow.response = http.Response.make(
        status, f"kata: {msg}\n".encode(), {"Content-Type": "text/plain"}
    )


class Egress:
    def _gate(self, flow: http.HTTPFlow) -> str | None:
        """Return the real destination host, or None having rejected the flow."""
        host = _host_only(flow.request.host)
        claimed = _host_only(flow.request.host_header)
        if claimed and claimed != host:
            ctx.log.warn(f"SPOOF {host} claimed Host: {claimed} {flow.request.method}")
            _reject(flow, 403, f"host mismatch: connecting to {host}, claiming {claimed}")
            return None
        if not allowed(host):
            ctx.log.warn(f"DENY  {host} {flow.request.method} {flow.request.path}")
            # Names the profile: `kata status` reads the running policy from here.
            _reject(flow, 403, f"allowlist[{PROFILE}]: {host} not allowed")
            return None
        return host

    def http_connect(self, flow: http.HTTPFlow) -> None:
        """Refuse the tunnel itself, before an upstream connection exists."""
        self._gate(flow)

    def requestheaders(self, flow: http.HTTPFlow) -> None:
        host = self._gate(flow)
        if host is None:
            return

        # Not in _gate: a tunnel's method is CONNECT, so every read-only host would
        # be refused there.
        method, path = flow.request.method, flow.request.path or "/"
        if not method_allowed(host, method, path) and not _own_push(flow, host, path):
            ctx.log.warn(f"RONLY {host} {method} {path}")
            _reject(flow, 403, f"read-only: {method} {path} not allowed on {host}")
            return
        ctx.log.info(f"ALLOW {host} {method} {path}")

        # Keyed on the gated destination, never on what the client claimed.
        entry = UPSTREAM_KEYS.get(host)
        if entry is None:
            return
        env_name, style = entry
        if _presented(flow, style) != SENTINEL:
            # A real credential, or none at all. Never ours to touch.
            return

        if not _from_vm(flow):
            # Any user on the host can connect here; the keys are for the VMs.
            ctx.log.warn(f"KEYSWAP {host}: refused, the client is not a VM")
            _reject(flow, 403, f"{env_name} is only for the VMs")
            return

        if flow.request.scheme != "https":
            # The guest picks the scheme; the key must not cross the network in clear.
            ctx.log.warn(f"KEYSWAP {host}: refused over {flow.request.scheme}")
            _reject(flow, 403, f"{env_name} is only sent over https")
            return

        key = os.environ.get(env_name)
        if not key:
            # The provider's own 401 would name the wrong problem.
            ctx.log.warn(f"KEYSWAP {host}: sentinel sent but {env_name} unset on host")
            _reject(
                flow,
                502,
                f"{env_name} is not configured on the host.\n"
                f"Add '{env_name}=...' to the upstream keys file "
                f"(~/.config/kata/env, 0600), then: kata down && kata up",
            )
            return

        _install(flow, style, key)
        # Names only, never values — this line lands in `podman logs`.
        ctx.log.info(f"KEYSWAP {host} <- {env_name}")


addons = [Egress()]
