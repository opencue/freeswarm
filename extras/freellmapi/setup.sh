#!/usr/bin/env bash
# Install FreeLLMAPI (https://github.com/tashfeenahmed/freellmapi) as a local router on
# 127.0.0.1:3001, import the provider keys already in ~/.fcc/.env, and run it as a
# systemd user service. Re-running is safe: the existing .env and database are kept.
#
#   FREELLMAPI_DIR   dedicated build   (default ~/freellmapi)
#   FREELLMAPI_DATA  data + secrets    (default ~/.freellmapi)
set -euo pipefail
# Only the local service owns ~/.fcc/.env. Don't import a remote profile's
# provider credentials into this local router, even on a rerun.
case ${FCC_URL:-http://127.0.0.1:8082} in
  http://127.0.0.1:8082|http://127.0.0.1:8082/|http://localhost:8082|http://localhost:8082/) ;;
  *) echo 'Setup requires the local FCC service on port 8082' >&2; exit 1 ;;
esac
[[ -z ${FCC_HOME:-} || $FCC_HOME == "$HOME/.fcc" || $FCC_HOME -ef $HOME/.fcc ]] ||
  { echo 'Setup requires the default FCC home ~/.fcc' >&2; exit 1; }
export FCC_HOME="$HOME/.fcc"
export FCC_URL=http://127.0.0.1:8082
unset FCC_DIAG_CACHE
SRC=$(realpath -m -- "${FREELLMAPI_DIR:-$HOME/freellmapi}")
DATA=$(realpath -ms -- "${FREELLMAPI_DATA:-$HOME/.freellmapi}")
[[ $DATA == "$(realpath -m -- "$DATA")" ]] || { echo 'Use a non-symlink FreeLLMAPI data directory' >&2; exit 1; }
[[ ! $DATA$SRC =~ [[:cntrl:]] && $DATA/ != "$SRC/"* && $SRC/ != "$DATA/"* ]] ||
  { echo 'Use separate build and data directories' >&2; exit 1; }
script=$(realpath -e -- "$0")
[[ $script == /* ]] || exit 1
HERE=${script%/*}

# Don't hand a credential to an unrelated service already using port 3001.
router_healthy() {
  local pid
  pid=$(python3 -I -c 'import runpy,sys
pid = runpy.run_path(sys.argv[1])["listener_pid"]("freellmapi", 3001)
if not pid: sys.exit(1)
print(pid)' "$HERE/../../bin/fcc-diag") || return 1
  # A healthy listener can still belong to an earlier build or data tree.
  # Check the real cwd and open SQLite inode, not only the unit on disk.
  python3 -I -c 'import http.client,json,os,sys
pid,src,data = sys.argv[1:]
proc = "/proc/" + pid
def holds_db(fd):
    try:
        return os.path.samefile(fd.path, os.path.join(data, "freeapi.db"))
    except OSError:
        return False
if not os.path.samefile(proc + "/cwd", src) or not any(map(holds_db, os.scandir(proc + "/fd"))):
    sys.exit(1)
c=http.client.HTTPConnection("127.0.0.1",3001,timeout=2)
c.request("GET","/api/ping")
r=c.getresponse()
sys.exit(r.status != 200 or json.loads(r.read(4096)).get("status") != "ok")' "$pid" "$SRC" "$DATA" || return 1
  [[ $(systemctl --user show --property=MainPID --value freellmapi.service) == "$pid" ]]
}
[[ $# == 0 || ( $# == 1 && $1 == --check ) ]] || { echo 'usage: setup.sh [--check]' >&2; exit 2; }
command -v ss >/dev/null || { echo 'Install iproute2 (ss) first.' >&2; exit 1; }
umask 077
if [[ $# == 0 ]]; then mkdir -p "$DATA"; fi
# Lock the directory itself, not a replaceable file inside it. A second
# setup waits until the first has saved the key from the running service.
exec 9< "$DATA"
flock -w 120 9 || { echo 'FreeLLMAPI setup is already in progress' >&2; exit 1; }
python3 -I - "$DATA" <<'PY'
from pathlib import Path
import os, stat, sys
data = Path(sys.argv[1])
st = data.lstat()
if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid() or st.st_mode & 0o077:
    sys.exit("FreeLLMAPI data must be a private directory owned by this user (0700)")
for name in (".env", "freeapi.db", "freeapi.db-shm", "freeapi.db-wal", "freeapi.db-journal",
             "build.id", "freellmapi.config.json"):
    try:
        st = (data / name).lstat()
    except FileNotFoundError:
        continue
    if (not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or st.st_nlink != 1
            or (name == ".env" and st.st_mode & 0o077)):
        sys.exit(f"Unsafe FreeLLMAPI file: {name}")
PY

# Refuse a foreign unit before modifying any build or provider data.
service_unit() {
  python3 -I - "$HERE/freellmapi.service" "$SRC" "$DATA" "$1" <<'PY'
from pathlib import Path
import sys
template, src, data = map(Path, sys.argv[1:4])
def unit_path(path):
    value = str(path.resolve())
    if not value.isprintable():
        sys.exit("invalid service path")
    return value.replace("%", "%%")
unit = template.read_text().replace("%h/freellmapi", unit_path(src)).replace("%h/.freellmapi", unit_path(data))
target = Path.home() / ".config/systemd/user/freellmapi.service"
if any(target.with_name(target.name + ".d").glob("*.conf")):
    sys.exit("Not using a freellmapi.service with local overrides")
if target.is_symlink() or (target.exists() and (not target.is_file() or target.read_text() != unit)):
    sys.exit("Not replacing an existing freellmapi.service; check the user unit first")
if sys.argv[4] == "install" and not target.exists():
    target.parent.mkdir(parents=True, exist_ok=True)
    with target.open("x") as f:
        f.write(unit)
PY
}
# A matching file is not enough if the manager loaded a different unit
# or merged drop-ins which change its command or environment.
loaded_unit() {
  local fragment overrides
  fragment=$(systemctl --user show --property=FragmentPath --value freellmapi.service) || return 1
  overrides=$(systemctl --user show --property=DropInPaths --value freellmapi.service) || return 1
  [[ $fragment == "$HOME/.config/systemd/user/freellmapi.service" && -z $overrides ]] ||
    { echo 'Unexpected FreeLLMAPI unit or drop-ins' >&2; return 1; }
}
service_unit check
if [[ -f $HOME/.config/systemd/user/freellmapi.service ]]; then loaded_unit; fi
was_active=0
if systemctl --user is-active --quiet freellmapi.service; then
  [[ -f $HOME/.config/systemd/user/freellmapi.service ]] && router_healthy ||
    { echo 'Not replacing an unrelated or unhealthy running FreeLLMAPI service' >&2; exit 1; }
  was_active=1
fi
# Never run npm or Git from a reused checkout. Build a fresh archive of the
# pin. Reuse only the complete unchanged installation (including ignored files).
upstream=https://github.com/tashfeenahmed/freellmapi.git
revision=dc8228cd45f498ffe37f20920af480207cc3745e
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY TAR_OPTIONS
export GIT_NO_REPLACE_OBJECTS=1
build_id() {
  tar --sort=name --mtime=@0 -C "$1" -cf - . | sha256sum | cut -d' ' -f1
}
if [[ -e $SRC || ${1:-} == --check ]]; then
  [[ -f $DATA/build.id && -d $SRC ]] || { echo 'Use a new FREELLMAPI_DIR, not an existing checkout.' >&2; exit 1; }
  digest=$(build_id "$SRC")
  [[ $(cat "$DATA/build.id") == "$revision $digest" ]] ||
    { echo 'FreeLLMAPI build changed. Restore it, or stop the service and move the modified build aside before rerunning setup at the same path.' >&2; exit 1; }
  if [[ ${1:-} == --check ]]; then
    [[ $was_active == 1 && -f $DATA/.env && -f $DATA/freeapi.db ]] || exit 1
  fi
else
  mkdir -p "$(dirname "$SRC")"
  stage=$(mktemp -d "$SRC.stage.XXXXXXXX")
  trap 'rm -rf -- "$stage"' EXIT
  git init -q --bare --template= "$stage/upstream"
  git -C "$stage/upstream" fetch --depth 1 "$upstream" "$revision"
  [[ $(git -C "$stage/upstream" rev-parse FETCH_HEAD) == "$revision" ]] || exit 1
  mkdir "$stage/build"
  git -C "$stage/upstream" archive --format=tar "$revision" | tar -xf - -C "$stage/build"
  # Never pass the operator's provider credentials or npm config into
  # dependency install scripts. Keep the temporary cache out of the build.
  mkdir "$stage/home"
  (cd "$stage/build"
    env -i HOME="$stage/home" PATH="$PATH" LANG=C.UTF-8 npm ci --no-audit --no-fund
    env -i HOME="$stage/home" PATH="$PATH" LANG=C.UTF-8 npm run build)
  digest=$(build_id "$stage/build")
  # Write the receipt first: if interrupted before publication a retry can
  # rebuild, but a published directory must never lack its digest.
  printf '%s %s\n' "$revision" "$digest" > "$DATA/build.id"
  mv -nT -- "$stage/build" "$SRC"
  [[ ! -e $stage/build ]] || exit 1
  rm -rf -- "$stage"
  trap - EXIT
fi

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
if [[ -f $DATA/freellmapi.config.json ]]; then
  echo 'Existing declarative config: migrate it in FreeLLMAPI before setup. No secrets removed.' >&2
  exit 1
fi
python3 -I - "$DATA/.env" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
required = {"HOST":"127.0.0.1", "PORT":"3001", "NODE_ENV":"production",
            "FREEAPI_DB_PATH":str(path.parent / "freeapi.db")}
allowed = required.keys() | {"ENCRYPTION_KEY", "FREELLMAPI_ADMIN_EMAIL", "FREELLMAPI_ADMIN_PASSWORD", "FREELLMAPI_KEY"}
values = {}
for line in path.read_text().splitlines():
    name, sep, value = line.partition("=")
    if not sep or name in values or name not in allowed or "\\" in value:
        sys.exit("Unexpected FreeLLMAPI environment; review the service settings")
    values[name] = value
if not required.items() <= values.items() or not values.get("ENCRYPTION_KEY") or not values.get("FREELLMAPI_ADMIN_PASSWORD"):
    sys.exit("Expected the configured database and a loopback-only service on port 3001")
PY
read_unified_key() {
  KEY=$(cd "$SRC/server" && node -e 'const D=require("better-sqlite3");const db=new D(process.argv[1],{readonly:true});console.log(db.prepare("SELECT value FROM settings WHERE key=?").get("unified_api_key")?.value ?? "")' "$DATA/freeapi.db")
  [[ -n $KEY && $KEY != *[[:space:]]* ]] || { echo 'No valid unified API key found' >&2; exit 1; }
}
if [[ ${1:-} == --check ]]; then
  # A restored database can still have the same inode and a healthy ping.
  # Check the credential without printing it or bootstrapping any new rows.
  read_unified_key
  [[ $KEY == "$(sed -n 's/^FREELLMAPI_KEY=//p' "$DATA/.env")" ]] ||
    { echo 'FreeLLMAPI key changed; rerun setup before registering.' >&2; exit 1; }
  exit 0
fi
# Check the database itself: restoring a backup in place can keep the
# same inode. Only bootstrap missing rows, never replay a completed import.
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
if not cfg["keys"]:
    sys.exit("No supported FCC provider keys to import")
bootstrap = """
import {readFileSync} from "node:fs";
import {initDb} from "./dist/db/index.js";
import {applyDeclarativeConfig} from "./dist/services/declarative-config.js";
import {userCount, verifyCredentials} from "./dist/services/auth.js";
import {decrypt} from "./dist/lib/crypto.js";
const config = JSON.parse(readFileSync(0, "utf8"));
const db = initDb(process.env.FREEAPI_DB_PATH);
const fresh = userCount() === 0;
const owns = () => verifyCredentials(config.admin.email, config.admin.password);
if (!fresh && !owns()) throw new Error("Unrecognized database owner");
const find = db.prepare("SELECT encrypted_key, iv, auth_tag FROM api_keys WHERE platform=? AND label=? AND base_url IS NULL");
function missing(entry) {
    const rows = find.all(entry.platform, entry.label);
    if (!rows.length) return true;
    if (rows.length !== 1) throw new Error("Ambiguous provider credentials");
    const [row] = rows;
    if (decrypt(row.encrypted_key, row.iv, row.auth_tag) !== entry.key)
        throw new Error("Different provider credential");
    return false;
}
const keys = config.keys.filter(missing);
if (fresh || keys.length) applyDeclarativeConfig(fresh ? {...config, keys} : {keys});
if (!owns() || config.keys.some(missing)) process.exitCode = 1;
db.close();
"""
child_env = dict(HOME=os.environ["HOME"], PATH=os.environ["PATH"], NODE_ENV="production",
                 ENCRYPTION_KEY=admin["ENCRYPTION_KEY"], FREEAPI_DB_PATH=admin["FREEAPI_DB_PATH"])
result = subprocess.run(["node", "--input-type=module", "-e", bootstrap], env=child_env,
                        input=json.dumps(cfg), text=True, cwd=sys.argv[3], capture_output=True)
if result.returncode:
    sys.exit("FreeLLMAPI import failed. Check the build, database owner and provider credentials.")
print("verified providers:", [k["platform"] for k in cfg["keys"]])
PY

service_unit install
systemctl --user daemon-reload
loaded_unit
tmp=""
stop_failed_start() {
  (( was_active )) || systemctl --user stop freellmapi.service || :
  [[ -z $tmp ]] || rm -f -- "$tmp"
}
trap stop_failed_start EXIT
(( was_active )) || systemctl --user start freellmapi.service 9<&-

# Wait for the server, then store the unified key next to the other secrets.
for attempt in {1..30}; do
  router_healthy 2>/dev/null && break
  if (( attempt == 30 )); then echo 'FreeLLMAPI health check failed' >&2; exit 1; fi
  sleep 1
done
read_unified_key
tmp=$(mktemp "$DATA/.env.XXXXXX")
awk '!/^FREELLMAPI_KEY=/' "$DATA/.env" > "$tmp"
printf 'FREELLMAPI_KEY=%s\n' "$KEY" >> "$tmp"
mv -- "$tmp" "$DATA/.env"
systemctl --user enable freellmapi.service
trap - EXIT
echo "FreeLLMAPI running on http://127.0.0.1:3001 (dashboard login: see $DATA/.env)"
echo "Next: $HERE/register-fcc.sh  — adds it to FCC as a custom provider"
