#!/usr/bin/env bash
set -euo pipefail

# Download only the default Pipeline-A assets that are not already available on
# this machine. Existing Hunyuan3D, SAM3, FoundationPose, Any6D and VOID weights
# are intentionally reused and are not downloaded here.
source /root/proxyon.sh
source /root/miniconda3/etc/profile.d/conda.sh
conda activate fantasyworld

export XDG_CACHE_HOME="${XDG_CACHE_HOME:-/root/autodl-tmp/.cache}"
export HF_HOME="${HF_HOME:-${XDG_CACHE_HOME}/huggingface}"
export TORCH_HOME="${TORCH_HOME:-${XDG_CACHE_HOME}/torch}"
export U2NET_HOME="${U2NET_HOME:-${XDG_CACHE_HOME}/u2net}"
export SIMFOUNDRY_CLIP_CACHE="${SIMFOUNDRY_CLIP_CACHE:-${XDG_CACHE_HOME}/clip}"
export HF_HUB_DISABLE_XET=1

EXPECTED_TORCH="2.8.0+cu128"
BEFORE_TORCH="$(python -c 'import torch; print(torch.__version__)')"
if [[ "${BEFORE_TORCH}" != "${EXPECTED_TORCH}" ]]; then
  echo "Refusing to continue: expected torch ${EXPECTED_TORCH}, found ${BEFORE_TORCH}." >&2
  exit 1
fi

python - <<'PY'
from huggingface_hub import snapshot_download

for repo_id in (
    "depth-anything/DA3NESTED-GIANT-LARGE-1.1",
    "sentence-transformers/all-mpnet-base-v2",
):
    print(f"Downloading {repo_id} ...", flush=True)
    snapshot_download(repo_id=repo_id)

print("Downloading the two Prior-Depth-Anything files used by official Stage 5 ...", flush=True)
snapshot_download(
    repo_id="Rain729/Prior-Depth-Anything",
    allow_patterns=["depth_anything_v2_vitl.pth", "prior_depth_anything_vitb.pth"],
)
PY

# OpenAI CLIP ViT-B/16 (Stage 5).
python -c "import os, clip; clip.load('ViT-B/16', device='cpu', download_root=os.environ['SIMFOUNDRY_CLIP_CACHE'])"

# BRIA RMBG ONNX model (Stages 6 and B1).
python -c "from rembg import new_session; new_session('bria-rmbg', providers=['CPUExecutionProvider'])"

AFTER_TORCH="$(python -c 'import torch; print(torch.__version__)')"
if [[ "${AFTER_TORCH}" != "${BEFORE_TORCH}" ]]; then
  echo "ERROR: torch changed from ${BEFORE_TORCH} to ${AFTER_TORCH}." >&2
  exit 1
fi
echo "Done. Torch is unchanged at ${AFTER_TORCH}."
