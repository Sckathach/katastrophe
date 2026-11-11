#!/usr/bin/env bash
# kata-install-cuda — the NVIDIA driver inside the sandbox guest.
#
# Run by cloud-init during every `kata build-base`. Inside a session its result
# dies with the overlay: change the build, not the guest.
#
# Why the guest driver version is unconstrained by the host's: with VFIO the
# guest owns the physical GPU outright — the host has unbound it from `nvidia`
# and bound it to vfio-pci, so there is no host driver in the path at all. This
# is the opposite of the old CDI/container arrangement, where the container had
# to match the host driver exactly because it was borrowing the host's libs.
#
# Egress note: this needs developer.download.nvidia.com and the Ubuntu archive.
# Both are in proxy/mitmproxy/allowlist.py. If you run it during a session, the
# gate must be up (`kata up`); if you run it during a build, there is no gate.
set -euo pipefail

[[ $EUID -eq 0 ]] || {
  echo "run as root: sudo kata-install-cuda" >&2
  exit 1
}

DISTRO="${DISTRO:-ubuntu2404}"
ARCH="${ARCH:-x86_64}"
KEYRING_URL="https://developer.download.nvidia.com/compute/cuda/repos/${DISTRO}/${ARCH}/cuda-keyring_1.1-1_all.deb"

echo "[1/2] adding NVIDIA CUDA repository (${DISTRO}/${ARCH})"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/cuda-keyring.deb" "$KEYRING_URL"
dpkg -i "$tmp/cuda-keyring.deb"
apt-get update

# The driver only. torch/jax wheels ship their own CUDA runtime and libraries
# (the nvidia-* pip packages) and triton its own ptxas; `cuda-toolkit` was
# several GB of nvcc and -dev libraries that timed the build out at 1 MB/s.
# To compile CUDA C++, pip install nvidia-cuda-nvcc-cu13 in the venv.
echo "[2/2] installing the driver (this is the slow part)"
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
  cuda-drivers

apt-get clean

echo
echo "[ok] installed. Verify AFTER a reboot with the GPU attached:"
echo "       nvidia-smi"
echo "     If nvidia-smi reports 'no devices', the card was not passed through —"
echo "     check 'kata gpu-mode status' on the HOST and that you used 'kata vm --gpu'."
