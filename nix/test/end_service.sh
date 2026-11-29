#!/usr/bin/env bash
# Stop the Strata server and engine started by runq3.sh for DIR.
# Run from inside `nix develop`: ./nix/test/end_service.sh /path/to/dir
set -euo pipefail

[[ $# -eq 1 && -d $1 ]] || {
  printf 'usage: %s DIR\n' "$0" >&2
  exit 2
}
TARGET=$(cd -- "$1" && pwd -P)

CFG=$TARGET/strata-iq3_s.json
PACK=$TARGET/pack
SHARD1=Qwen3.8-Flash-Next-GSQ-RCO-IQ3_S-00001-of-00002.gguf

PORT=$(python3 - "$CFG" <<'PY'
import json, sys
try:
    print(int(json.load(open(sys.argv[1], encoding="utf-8")).get("port", 8080)))
except Exception:
    print(8080)
PY
)

# Match the executable and the whole command line, never a loose pkill pattern.
# Ancestors are skipped so this script (or its caller) is never killed.
pids_with() {
  python3 - "$@" <<'PY'
import os, sys
hint, *needles = sys.argv[1:]
needles = [n.encode() for n in needles]
ancestors, pid = set(), os.getpid()
while pid > 1 and pid not in ancestors:
    ancestors.add(pid)
    try:
        pid = int(open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()[1])
    except (OSError, ValueError, IndexError):
        break
for name in os.listdir("/proc"):
    if not name.isdigit() or int(name) in ancestors:
        continue
    try:
        exe = os.readlink(f"/proc/{name}/exe")
        cmd = open(f"/proc/{name}/cmdline", "rb").read().replace(b"\0", b" ")
    except OSError:
        continue
    if hint in os.path.basename(exe) and all(n in cmd for n in needles):
        print(name)
PY
}

mapfile -t SERVER_PIDS < <(pids_with python "strata.py serve" "--config $CFG" "--port $PORT")
mapfile -t ENGINE_PIDS < <(pids_with strata "/bin/strata --serve" "--pack $PACK" "--native $TARGET/$SHARD1")

stop() {
  local name=$1 pid
  shift
  (($#)) || return 0
  printf 'Stopping %s: PIDs %s\n' "$name" "$*"
  for pid in "$@"; do kill -TERM "$pid" 2>/dev/null || true; done
  for ((i = 0; i < 30; i++)); do
    for pid in "$@"; do kill -0 "$pid" 2>/dev/null && continue 2; done
    return 0
  done
  printf '%s did not stop in 30s; forcing it.\n' "$name" >&2
  for pid in "$@"; do kill -KILL "$pid" 2>/dev/null || true; done
}

if ((${#SERVER_PIDS[@]} == 0 && ${#ENGINE_PIDS[@]} == 0)); then
  printf 'No Strata service is running for %s.\n' "$TARGET"
  exit 0
fi
stop server "${SERVER_PIDS[@]}"
stop engine "${ENGINE_PIDS[@]}"

if command -v curl >/dev/null &&
   curl -fsS --max-time 2 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then
  printf 'warning: port %s is still answering; another service may be using it.\n' "$PORT" >&2
else
  printf 'Strata for %s is stopped.\n' "$TARGET"
fi
