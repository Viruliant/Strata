#!/usr/bin/env bash
# Stop the Strata service started by run_Qwen4_35b.sh.
# nix develop --command ./nix/new_tests/end_service.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
strata launch --stop --port 8080
