#!/usr/bin/env bash
# GUEST, build boot only, as root: what the image adds on top of apt. Everything
# lands in /opt/kata and /usr/local, never in the home: the volume shadows it.
# One failed download must not cost the whole build: it is retried, then
# reported on the console, where build-base.sh greps for MISSING.
set -uo pipefail
export HOME=/root
K=/opt/kata
export UV_TOOL_DIR=$K/uv/tools UV_PYTHON_INSTALL_DIR=$K/uv/python UV_TOOL_BIN_DIR=/usr/local/bin
export UV_CACHE_DIR=/tmp/uv-cache

say() { echo "kata-provision: $*" | tee /dev/console; }
want() { # want NAME CMD...
  local name="$1" i
  shift
  for i in 1 2 3; do
    if "$@"; then
      say "ok $name"
      return 0
    fi
    sleep $((i * 5))
  done
  say "MISSING $name"
}

nvim_release() { # Ubuntu ships 0.9, NvChad needs 0.11
  curl -fsSL -o /tmp/nvim.tgz https://github.com/neovim/neovim/releases/latest/download/nvim-linux-x86_64.tar.gz &&
    rm -rf /opt/nvim && mkdir /opt/nvim &&
    tar -xzf /tmp/nvim.tgz -C /opt/nvim --strip-components=1 &&
    ln -sf /opt/nvim/bin/nvim /usr/local/bin/nvim && nvim --version
}
typst_release() {
  curl -fsSL -o /tmp/typst.txz https://github.com/typst/typst/releases/latest/download/typst-x86_64-unknown-linux-musl.tar.xz &&
    tar -xJf /tmp/typst.txz -C /tmp && install -m 755 /tmp/typst-*/typst /usr/local/bin/typst
}

want claude npm install -g --prefix /usr/local @anthropic-ai/claude-code
want claude-openrouter install -m 755 $K/claude-openrouter /usr/local/bin/claude-openrouter
want nvim nvim_release
want typst typst_release
want gh apt-get install -y gh
want yq uv tool install yq
want ast-grep uv tool install ast-grep-cli
want pre-commit uv tool install pre-commit
want hf uv tool install huggingface_hub

chmod +x $K/kata-home.sh
chmod -R u=rwX,go=rX $K /opt/nvim
rm -rf /tmp/uv-cache /tmp/nvim.tgz /tmp/typst* /root/.npm
say "claude $(claude --version 2>&1 | head -1)"
exit 0
