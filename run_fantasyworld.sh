#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source /root/miniconda3/etc/profile.d/conda.sh
conda activate fantasyworld

export XDG_CACHE_HOME="${XDG_CACHE_HOME:-/root/autodl-tmp/.cache}"
export HF_HOME="${HF_HOME:-${XDG_CACHE_HOME}/huggingface}"
export TORCH_HOME="${TORCH_HOME:-${XDG_CACHE_HOME}/torch}"
export U2NET_HOME="${U2NET_HOME:-${XDG_CACHE_HOME}/u2net}"
export SIMFOUNDRY_CLIP_CACHE="${SIMFOUNDRY_CLIP_CACHE:-${XDG_CACHE_HOME}/clip}"
export HY3DGEN_MODELS="${HY3DGEN_MODELS:-/root/autodl-tmp/hf_cache_hunyuan3d21/hy3dgen}"
export SIMFOUNDRY_DINOV2_GIANT="${SIMFOUNDRY_DINOV2_GIANT:-/root/autodl-tmp/Hunyuan3D-2.1/models/dinov2-giant}"
export SIMFOUNDRY_SAM3_CHECKPOINT="${SIMFOUNDRY_SAM3_CHECKPOINT:-${ROOT}/checkpoints/sam3.pt}"
export PYTHONPATH="${ROOT}/deps/sam3:${ROOT}/deps/Depth-Anything-3/src:${ROOT}/deps/Prior-Depth-Anything${PYTHONPATH:+:${PYTHONPATH}}"

cd "${ROOT}"
exec bash scripts/pipeline/A_reconstruction/run.sh --no-env-switch "$@"
