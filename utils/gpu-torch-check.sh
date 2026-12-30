#!/usr/bin/env bash
# gpu-torch-check.sh — GUEST: the GPU is visible, torch sees it, a matmul and
# torch.compile (triton + the C compiler) work. From the HOST, in a --gpu session:
#   kata ssh NAME 'bash -s' < utils/gpu-torch-check.sh
set -euo pipefail

echo "== nvidia-smi"
nvidia-smi -L

# In the home, so the next check reuses it; the uv cache lands there too.
VENV="${HOME}/.venvs/torchcheck"
echo "== torch install (first run downloads ~3 GB through the proxy)"
[[ -x "${VENV}/bin/python" ]] || uv venv -q "$VENV"
# uv's default is 30s of silence per read; the link here is slow.
export UV_HTTP_TIMEOUT=300
time uv pip install -q --python "${VENV}/bin/python" torch numpy

echo "== torch"
"${VENV}/bin/python" - <<'PY'
import time, torch
print("torch", torch.__version__, "cuda", torch.version.cuda,
      "available", torch.cuda.is_available())
print("device", torch.cuda.get_device_name(0))

a = torch.randn(4096, 4096, device="cuda")
torch.cuda.synchronize(); t = time.time()
for _ in range(10):
    b = a @ a
torch.cuda.synchronize()
print(f"matmul ok, {10 * 2 * 4096**3 / (time.time() - t) / 1e12:.1f} TFLOP/s fp32")

f = torch.compile(lambda x: torch.sin(x) ** 2 + torch.cos(x) ** 2)
t = time.time(); y = f(a); torch.cuda.synchronize()
print(f"torch.compile ok in {time.time() - t:.1f}s, max |sin²+cos²-1| = {(y - 1).abs().max().item():.2e}")
PY
