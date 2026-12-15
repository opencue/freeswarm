#!/usr/bin/env bash
# Install FreeLLMAPI (https://github.com/tashfeenahmed/freellmapi) as a local router on
# 127.0.0.1:3001, import the provider keys already in ~/.fcc/.env, and run it as a
# systemd user service. Re-running is safe: the existing .env and database are kept.
#
#   FREELLMAPI_DIR   source checkout   (default ~/freellmapi)
#   FREELLMAPI_DATA  data + secrets    (default ~/.freellmapi)
set -euo pipefail
SRC=${FREELLMAPI_DIR:-$HOME/freellmapi}
DATA=$(realpath -m -- "${FREELLMAPI_DATA:-$HOME/.freellmapi}")
[[ $DATA != *[[:cntrl:]]* ]] || { echo 'Invalid data path' >&2; exit 1; }
HERE=$(cd "$(dirname "$0")" && pwd)

# Do not execute npm scripts from a floating branch or an unrelated checkout.
upstream=https://github.com/tashfeenahmed/freellmapi.git
revision=dc8228cd45f498ffe37f20920af480207cc3745e
export GIT_NO_REPLACE_OBJECTS=1
if [[ ! -e $SRC ]]; then
  git init -q "$SRC"
  git -C "$SRC" remote add origin "$upstream"
  git -C "$SRC" fetch --depth 1 origin "$revision"
  git -C "$SRC" checkout -q --detach "$revision"
fi
if [[ ! -d $SRC/.git || $(git -C "$SRC" remote get-url origin) != "$upstream" ||
      $(git -C "$SRC" rev-parse HEAD) != "$revision" || -e $SRC/.npmrc ]]; then
  echo "Expected a clean $upstream at $revision. Set FREELLMAPI_DIR to a new path." >&2
  exit 1
fi
changes=$(git -C "$SRC" status --porcelain --untracked-files=normal)
[[ -z $changes ]] || { echo 'FreeLLMAPI checkout has local changes; not building.' >&2; exit 1; }
(cd "$SRC" && npm ci --no-audit --no-fund && npm run build)

umask 077
mkdir -p "$DATA"
if [ ! -f "$DATA/.env" ]; then
  if [[ -e $DATA/freeapi.db || -e $DATA/freellmapi.config.json ]]; then
    echo 'Restore the original FreeLLMAPI .env before using existing data.' >&2; exit 1
  fi
  PW=$(openssl rand -hex 12)
  ENCRYPTION_KEY=$(openssl rand -hex 32)
  [[ $PW =~ ^[0-9a-f]{24}$ && $ENCRYPTION_KEY =~ ^[0-9a-f]{64}$ ]] || exit 1
  tmp=$(mktemp "$DATA/.env.XXXXXX")
  trap 'rm -f -- "$tmp"' EXIT
  cat > "$tmp" <<EOF
ENCRYPTION_KEY=$ENCRYPTION_KEY
NODE_ENV=production
HOST=127.0.0.1
PORT=3001
FREEAPI_DB_PATH=$DATA/freeapi.db
FREELLMAPI_ADMIN_EMAIL=admin@localhost.local
FREELLMAPI_ADMIN_PASSWORD=$PW
EOF
  mv -- "$tmp" "$DATA/.env"
  trap - EXIT
fi
# Import over stdin, never through an extra plaintext config or argv. A
# failed import can be repeated until a healthy service yields a unified key.
if [[ -f $DATA/freellmapi.config.json ]] || grep -q '^FREEAPI_CONFIG_PATH=.' "$DATA/.env"; then
  echo 'Existing declarative config: migrate it in FreeLLMAPI before setup. No secrets removed.' >&2
  exit 1
fi
if [[ ! -s $DATA/freeapi.db ]] || ! grep -q '^FREELLMAPI_KEY=.' "$DATA/.env"; then
  python3 -I - "$HERE/../../bin/fcc-diag" "$DATA/.env" "$SRC/server" <<'PY'
import json, os, runpy, subprocess, sys
diag = runpy.run_path(sys.argv[1])
env = diag["env_values"]()
admin = dict(line.split("=", 1) for line in open(sys.argv[2]).read().splitlines() if "=" in line)
if not admin.get("ENCRYPTION_KEY") or not admin.get("FREELLMAPI_ADMIN_PASSWORD"):
    sys.exit("Incomplete FreeLLMAPI .env; restore the original settings")
pairs = [("nvidia", "NVIDIA_NIM_API_KEY"), ("openrouter", "OPENROUTER_API_KEY"),
         ("cerebras", "CEREBRAS_API_KEY"), ("groq", "GROQ_API_KEY"), ("mistral", "MISTRAL_API_KEY")]
cfg = {"admin": {"email": admin.get("FREELLMAPI_ADMIN_EMAIL", "admin@localhost.local"),
                 "password": admin["FREELLMAPI_ADMIN_PASSWORD"]},
       "keys": [{"platform": p, "key": key, "label": "fcc"}
                for p, e in pairs if (key := diag["first_key"](env.get(e, "")))],
       "routing": {"strategy": "balanced"}}
bootstrap = """
import {readFileSync} from "node:fs";
import {initDb} from "./dist/db/index.js";
import {applyDeclarativeConfig} from "./dist/services/declarative-config.js";
import {userCount} from "./dist/services/auth.js";
const config = JSON.parse(readFileSync(0, "utf8"));
const db = initDb(process.env.FREEAPI_DB_PATH);
const result = applyDeclarativeConfig(config);
if (!userCount() || result.keys !== config.keys.length) process.exitCode = 1;
db.close();
"""
child_env = dict(HOME=os.environ["HOME"], PATH=os.environ["PATH"], NODE_ENV="production",
                 ENCRYPTION_KEY=admin["ENCRYPTION_KEY"], FREEAPI_DB_PATH=admin["FREEAPI_DB_PATH"])
result = subprocess.run(["node", "--input-type=module", "-e", bootstrap], env=child_env,
                        input=json.dumps(cfg), text=True, cwd=sys.argv[3], capture_output=True)
if result.returncode:
    sys.exit("FreeLLMAPI import failed. Check the build and provider selection, then rerun setup.")
print("imported keys:", [k["platform"] for k in cfg["keys"]])
PY
fi

mkdir -p "$HOME/.config/systemd/user"
python3 -I - "$HERE/freellmapi.service" "$SRC" "$DATA" <<'PY'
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
  python3 -I -c 'import urllib.request;urllib.request.urlopen("http://127.0.0.1:3001/health",timeout=2)' 2>/dev/null && break
  if (( attempt == 30 )); then echo 'FreeLLMAPI health check failed' >&2; exit 1; fi
  sleep 1
done
KEY=$(cd "$SRC/server" && node -e 'const D=require("better-sqlite3");const db=new D(process.argv[1],{readonly:true});console.log(db.prepare("SELECT value FROM settings WHERE key=?").get("unified_api_key")?.value ?? "")' "$DATA/freeapi.db")
[[ -n $KEY && $KEY != *[[:space:]]* ]] || { echo 'No valid unified API key found' >&2; exit 1; }
tmp=$(mktemp "$DATA/.env.XXXXXX")
trap 'rm -f -- "$tmp"' EXIT
awk '!/^FREELLMAPI_KEY=/' "$DATA/.env" > "$tmp"
printf 'FREELLMAPI_KEY=%s\n' "$KEY" >> "$tmp"
mv -- "$tmp" "$DATA/.env"
trap - EXIT
echo "FreeLLMAPI running on http://127.0.0.1:3001 (dashboard login: see $DATA/.env)"
echo "Next: $HERE/register-fcc.sh  — adds it to FCC as a custom provider"
