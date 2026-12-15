#!/usr/bin/env bash
# Install FreeLLMAPI (https://github.com/tashfeenahmed/freellmapi) as a local router on
# 127.0.0.1:3001, import the provider keys already in ~/.fcc/.env, and run it as a
# systemd user service. Re-running is safe: the existing .env and database are kept.
#
#   FREELLMAPI_DIR   source checkout   (default ~/freellmapi)
#   FREELLMAPI_DATA  data + secrets    (default ~/.freellmapi)
set -euo pipefail
SRC=${FREELLMAPI_DIR:-$HOME/freellmapi}
DATA=${FREELLMAPI_DATA:-$HOME/.freellmapi}
HERE=$(cd "$(dirname "$0")" && pwd)

[ -d "$SRC/.git" ] || git clone --depth 1 https://github.com/tashfeenahmed/freellmapi.git "$SRC"
(cd "$SRC" && npm ci --no-audit --no-fund && npm run build)

umask 077
mkdir -p "$DATA"
if [ ! -f "$DATA/.env" ]; then
  PW=$(openssl rand -hex 12)
  cat > "$DATA/.env" <<EOF
ENCRYPTION_KEY=$(openssl rand -hex 32)
NODE_ENV=production
HOST=127.0.0.1
PORT=3001
FREEAPI_DB_PATH=$DATA/freeapi.db
FREEAPI_CONFIG_PATH=$DATA/freellmapi.config.json
FREELLMAPI_ADMIN_EMAIL=admin@localhost.local
FREELLMAPI_ADMIN_PASSWORD=$PW
EOF
  # Import the provider keys FCC already has (FreeLLMAPI encrypts them at rest).
  # FCC's .env is data, not shell code. Use the same parser as fcc-diag,
  # including FCC 6.19's JSON key lists. Keep credentials off argv.
  python3 - "$DATA/freellmapi.config.json" "$HERE/../../bin/fcc-diag" 3<<<"$PW" <<'PY'
import json, os, runpy, sys
diag = runpy.run_path(sys.argv[2])
env = diag["env_values"]()
pairs = [("nvidia", "NVIDIA_NIM_API_KEY"), ("openrouter", "OPENROUTER_API_KEY"),
         ("cerebras", "CEREBRAS_API_KEY"), ("groq", "GROQ_API_KEY"), ("mistral", "MISTRAL_API_KEY")]
cfg = {"admin": {"email": "admin@localhost.local", "password": os.fdopen(3).read().rstrip("\n")},
       "keys": [{"platform": p, "key": key, "label": "fcc"}
                for p, e in pairs if (key := diag["first_key"](env.get(e, "")))],
       "routing": {"strategy": "balanced"}}
open(sys.argv[1], "w").write(json.dumps(cfg, indent=2))
print("imported keys:", [k["platform"] for k in cfg["keys"]])
PY
fi

mkdir -p "$HOME/.config/systemd/user"
python3 - "$HERE/freellmapi.service" "$SRC" "$DATA" <<'PY'
from pathlib import Path
import sys
template, src, data = map(Path, sys.argv[1:])
def unit_path(path):
    value = str(path.resolve())
    if not value.isprintable():
        sys.exit("invalid service path")
    return value.replace("%", "%%")
unit = template.read_text().replace("%h/freellmapi", unit_path(src)).replace("%h/.freellmapi", unit_path(data))
(Path.home() / ".config/systemd/user/freellmapi.service").write_text(unit)
PY
systemctl --user daemon-reload
systemctl --user enable --now freellmapi.service
systemctl --user restart freellmapi.service

# Wait for the server, then store the unified key next to the other secrets.
for attempt in {1..30}; do
  python3 -c 'import urllib.request;urllib.request.urlopen("http://127.0.0.1:3001/health",timeout=2)' 2>/dev/null && break
  if (( attempt == 30 )); then echo 'FreeLLMAPI health check failed' >&2; exit 1; fi
  sleep 1
done
if ! grep -q '^FREELLMAPI_KEY=' "$DATA/.env"; then
  KEY=$(cd "$SRC/server" && node -e 'const D=require("better-sqlite3");const db=new D(process.argv[1],{readonly:true});console.log(db.prepare("SELECT value FROM settings WHERE key=?").get("unified_api_key").value)' "$DATA/freeapi.db")
  echo "FREELLMAPI_KEY=$KEY" >> "$DATA/.env"
fi
echo "FreeLLMAPI running on http://127.0.0.1:3001 (dashboard login: see $DATA/.env)"
echo "Next: $HERE/register-fcc.sh  — adds it to FCC as a custom provider"
