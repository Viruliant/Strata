#!/usr/bin/env bash
# Serve DIR with Strata's launch command and ask the George Washington smoke question.
# nix develop --command ./nix/new_tests/run_Qwen4_35b.sh /path/to/Qwen4_35b_UD-IQ3_XXS
set -euo pipefail
DIR=${1:?usage: $0 DIR}
MODEL_DIR=$DIR/models/qwen4-35b-a3b
[[ -d $MODEL_DIR ]] || { printf 'error: %s is not a directory; run get_Qwen4_35b.sh first.\n' "$MODEL_DIR" >&2; exit 1; }
cd "$(dirname "$0")/../.."
PORT=8080
curl -fsS --max-time 3 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1 ||
  strata launch --gpu 0,1 --family qwen4-35b-a3b --model UD-IQ3_XXS --model-path "$MODEL_DIR" \
    --context 222333 --vision off --port "$PORT" --yes --no-tui
  # strata launch --family qwen4-35b-a3b --model UD-IQ3_XXS --model-path "$MODEL_DIR" \
  #   --context 32768 --vision off --port "$PORT" --yes --no-tui
for ((i = 0; i < 900; i++)); do
  curl -fsS --max-time 2 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1 && break
  sleep 1
done
curl -fsS --max-time 3 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1 || {
  printf 'error: the server did not become ready on port %s.\n' "$PORT" >&2; exit 1; }
payload=$(python3 - <<'PY'
import json
print(json.dumps({"model": "test", "messages": [{"role": "user", "content": "Who is the 1st president of the United States"}], "max_tokens": 1024, "temperature": 0}))
PY
)
response=$(curl -sS --max-time 300 "http://127.0.0.1:$PORT/v1/chat/completions" -H 'Content-Type: application/json' -d "$payload")
python3 - "$response" <<'PY'
import json, sys
choice = (json.loads(sys.argv[1]).get("choices") or [{}])[0]
text = choice.get("message", {}).get("content") or ""
reason = choice.get("finish_reason")
print("prompt: Who is the 1st president of the United States")
print("answer:", text)
ok = "george washington" in text.lower() and reason == "stop"
print("SMOKE TEST %s (finish_reason=%r)" % ("PASSED" if ok else "FAILED", reason))
sys.exit(0 if ok else 1)
PY
# if [[ ${STRATA_SMOKE_EXIT:-0} == 1 ]]; then
#   strata launch --stop --port "$PORT" || true
# fi
