#!/usr/bin/env bash
# Download and prepare Qwen4-35B UD-IQ3_XXS under DIR with Strata's own setup.
# Files land in DIR/models/qwen4-35b-a3b; no Python or engine is built here.
# nix develop --command ./nix/new_tests/get_Qwen4_35b.sh /path/to/Qwen4_35b_UD-IQ3_XXS
set -euo pipefail
DIR=${1:?usage: $0 DIR}
cd "$(dirname "$0")/../.."
./setup.sh --family qwen4-35b-a3b --model UD-IQ3_XXS \
  --data-dir "$DIR" --context 32768 --vision yes --yes --no-start
