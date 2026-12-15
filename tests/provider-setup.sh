#!/usr/bin/env bash
# Exercise the optional router without installing software or contacting an API.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
node=$(command -v node)
export HOME=$tmp PATH="$tmp/bin:$(getconf PATH)" FREELLMAPI_DIR="$tmp/src" FREELLMAPI_DATA="$tmp/data"
export FCC_LANG=en PYTHONPATH=$tmp FCC_URL=http://127.0.0.1:8082 FCC_BIN_DIR=$tmp/custom
unset FCC_HOME FCC_DIAG_CACHE FCC_WORKER_DIR PYTHONOPTIMIZE
export NPM_TOKEN=sentinel
mkdir -p "$tmp"/{bin,upstream/server,.fcc,custom}
ln -s "$node" "$tmp/bin/test-node"
# Run setup's actual JS bootstrap. Only the pinned server modules are
# stand-ins; the choice of credentials to verify/import is production code.
dist=$tmp/upstream/server/dist
mkdir -p "$dist"/{db,services,lib}
echo '{"type":"module"}' > "$dist/package.json"
cat > "$dist/db/index.js" <<'JS'
import {existsSync, readFileSync} from "node:fs";
export const initialized = () => existsSync(process.env.FREEAPI_DB_PATH) &&
    readFileSync(process.env.FREEAPI_DB_PATH, "utf8").trim() === "initialized";
export function initDb() {
    function all(platform, label) {
        if (!initialized() || label !== "fcc") return [];
        const key = {nvidia: "fixture-nim", openrouter: "fixture-legacy"}[platform];
        const rows = [{encrypted_key: key}];
        if (existsSync(process.env.HOME + "/duplicate")) rows.push({encrypted_key: "other"});
        return rows;
    }
    return {prepare: () => ({all, get: (...args) => all(...args)[0]}), close() {}};
}
JS
cat > "$dist/services/declarative-config.js" <<'JS'
import {appendFileSync, writeFileSync} from "node:fs";
import {credential} from "./auth.js";
export function applyDeclarativeConfig(config) {
    if (!config.admin?.password || config.keys.map(k => k.key).join() !== "fixture-nim,fixture-legacy")
        throw new Error("invalid import");
    appendFileSync(process.env.HOME + "/imports", "imported\n");
    writeFileSync(process.env.FREEAPI_DB_PATH + ".owner", credential(config.admin.email, config.admin.password));
    writeFileSync(process.env.FREEAPI_DB_PATH, "initialized\n");
}
JS
cat > "$dist/services/auth.js" <<'JS'
import {createHash} from "node:crypto";
import {readFileSync} from "node:fs";
import {initialized} from "../db/index.js";
export const userCount = () => +initialized();
export const credential = (...args) => createHash("sha256").update(JSON.stringify(args)).digest("hex");
export const verifyCredentials = (email, password) => initialized() &&
  readFileSync(process.env.FREEAPI_DB_PATH + ".owner", "utf8") === credential(email, password);
JS
echo 'export const decrypt = key => key;' > "$dist/lib/crypto.js"
ln -s /bin/true "$tmp/bin/sleep"
cat > "$tmp/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "$2" >> "$HOME/service-actions"
if [[ $2 == is-active ]]; then [[ ${WAS_ACTIVE:-0} == 1 ]]; exit; fi
if [[ $2 == show ]]; then
  if [[ $3 == --property=DropInPaths ]]; then echo "${DROPIN:-}"; exit; fi
  if [[ $3 == --property=FragmentPath ]]; then echo "$HOME/.config/systemd/user/freellmapi.service"; exit; fi
  if [[ ${!#} == fcc-server.service ]]; then echo 1357; else echo 2468; fi
fi
STUB
cat > "$tmp/bin/ss" <<'STUB'
#!/usr/bin/env bash
if [[ ${!#} == 'sport = :8082' ]]; then
  echo "LISTEN 0 128 127.0.0.1:8082 0.0.0.0:* users:((\"fcc-server\",pid=${FCC_LISTENER:-1357},fd=4))"
else
  echo "LISTEN 0 128 127.0.0.1:3001 0.0.0.0:* users:((\"node\",pid=${LISTENER:-2468},fd=3))"
fi
STUB
printf '#!/bin/sh\n[ -z "$NPM_TOKEN" ] || exit 72\ntouch "$(dirname "$0")/../built"\n' > "$tmp/bin/npm"
cat > "$tmp/bin/git" <<'STUB'
#!/usr/bin/env bash
[[ $1 != init ]] || exit 0
[[ $1 == -C && $2 != "$FREELLMAPI_DIR" ]] || exit 1
case $3 in
  fetch) [[ $* == *https://github.com/tashfeenahmed/freellmapi.git* ]] ;;
  rev-parse) echo "${REV:-dc8228cd45f498ffe37f20920af480207cc3745e}" ;;
  archive) tar -C "$HOME/upstream" -cf - . ;;
  *) exit 1 ;;
esac
STUB
cat > "$tmp/bin/node" <<'STUB'
#!/usr/bin/env bash
set -eu
[[ $* != *fixture-* ]] || exit 99
if [[ $1 == --input-type=module ]]; then
  # Another setup must not be able to initialize the same directory while
  # the first is importing with its just-created key.
  if flock -n "$HOME/data" true; then exit 99; fi
  [[ ! -e $HOME/reject-import ]] || exit 1
  exec test-node "$@"
else
  echo "${FAKE_KEY:-fixture-unified}"
fi
STUB
cat > "$tmp/bin/openssl" <<'STUB'
#!/usr/bin/env bash
if [[ ${RNG_FAIL:-0} == 1 && ${!#} == 32 ]]; then exit 1; fi
exec /usr/bin/openssl "$@"
STUB
cat > "$tmp/bin/python3" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == -I ]]; then shift; fi # allow the isolated test site's urllib mock below
if [[ $1 == -c && $2 == */api/ping* ]]; then exit "${HEALTH:-0}"; fi
for arg; do [[ $arg != fixture-* ]] || exit 99; done
exec /usr/bin/python3 "$@"
STUB
printf '#!/bin/sh\n[ -z "$FCC_DIAG_CACHE" ] || exit 73\ntouch "$HOME/routed"\n' > "$FCC_BIN_DIR/fcc-diag"
chmod +x "$tmp/bin/"{node,openssl,python3,git,npm,ss,systemctl} "$FCC_BIN_DIR/fcc-diag"
cat > "$tmp/.fcc/.env" <<'ENV'
NVIDIA_NIM_API_KEY='[{"value":"fixture-nim"}]'
OPENROUTER_API_KEY=fixture-legacy,unused
EXTRA=$(touch "$HOME/unsafe")
FCC_CUSTOM_PROVIDERS='[{"display_name":"Other","provider_id":"custom_0123456789abcdef0123456789abcdef"}]'
ENV
if FCC_URL=http://127.0.0.1:8899 extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
[[ ! -e $tmp/src && ! -e $tmp/data ]]
mkdir "$tmp/src"
if extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
rmdir "$tmp/src"
mkdir -p "$tmp/data"
chmod 755 "$tmp/data"
if extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
chmod 700 "$tmp/data"
ln -s "$tmp/victim" "$tmp/data/freeapi.db"
if extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
rm "$tmp/data/freeapi.db"
[[ ! -e $tmp/victim && ! -e $tmp/built ]]
if REV=wrong extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
[[ ! -e $tmp/built ]]
if RNG_FAIL=1 extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
[[ ! -f $tmp/data/.env && ! -e $tmp/data/freellmapi.config.json ]]
touch "$tmp/reject-import"
if extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
[[ ! -e $tmp/data/freellmapi.config.json && ! -e $tmp/imports ]]
rm "$tmp/reject-import"
[[ $(stat -c %a "$tmp/data/.env") == 600 ]]
cp "$tmp/data/.env" "$tmp/before"
mv "$tmp/.fcc/.env" "$tmp/keys"
touch "$tmp/.fcc/.env"
if extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
[[ ! -e $tmp/imports ]]
mv "$tmp/keys" "$tmp/.fcc/.env"
if HEALTH=1 extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
cmp "$tmp/data/.env" "$tmp/before"
[[ $(tail -1 "$tmp/service-actions") == stop ]]
if grep -qx enable "$tmp/service-actions"; then exit 1; fi
[[ ! -e $tmp/data/freellmapi.config.json && ! -e $tmp/unsafe ]]
grep -qF "EnvironmentFile=$tmp/data/.env" "$tmp/.config/systemd/user/freellmapi.service"
# Race two first-time key and database initializations, not two updates.
mv "$tmp/data" "$tmp/failed-start"
mv "$tmp/imports" "$tmp/imports.before"
mkdir -m 700 "$tmp/data"
cp "$tmp/failed-start/build.id" "$tmp/data/"
FAKE_KEY=fixture-rotated extras/freellmapi/setup.sh >> "$tmp/log" & setup=$!
FAKE_KEY=fixture-rotated extras/freellmapi/setup.sh >> "$tmp/log"
wait "$setup"
[[ $(wc -l < "$tmp/imports") == 1 && $(tail -1 "$tmp/service-actions") == enable ]]
[[ -s $tmp/imports && ! -e $tmp/data/freellmapi.config.json ]]
! grep -R -qE 'fixture-(nim|legacy)' "$tmp/data" || exit 1
grep -qx 'FREELLMAPI_KEY=fixture-rotated' "$tmp/data/.env"
[[ $(grep -c '^FREELLMAPI_KEY=' "$tmp/data/.env") == 1 ]]
cp "$tmp/data/.env" "$tmp/configured"
sed -i 's/^FREELLMAPI_ADMIN_PASSWORD=.*/FREELLMAPI_ADMIN_PASSWORD=wrong-fixture/' "$tmp/data/.env"
if extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
cp "$tmp/configured" "$tmp/data/.env"
touch "$tmp/duplicate"
if extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
rm "$tmp/duplicate"
[[ $(wc -l < "$tmp/imports") == 1 ]]
sed -i 's/fixture-nim/fixture-changed/' "$tmp/.fcc/.env"
if extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
sed -i 's/fixture-changed/fixture-nim/' "$tmp/.fcc/.env"
if WAS_ACTIVE=1 FAKE_KEY='invalid key' extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
[[ $(tail -1 "$tmp/service-actions") != stop ]]
cmp "$tmp/data/.env" "$tmp/configured"
unit="$tmp/.config/systemd/user/freellmapi.service"
mv "$unit" "$unit.saved"
echo unrelated > "$unit"
cp "$tmp/service-actions" "$tmp/before-service"
if extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
grep -qx unrelated "$unit"
cmp "$tmp/before-service" "$tmp/service-actions"
mv "$unit.saved" "$unit"
mv "$tmp/data/freeapi.db" "$tmp/previous-db"
(umask 077; echo db > "$tmp/data/freeapi.db")
FAKE_KEY=fixture-rotated extras/freellmapi/setup.sh >> "$tmp/log"
[[ $(wc -l < "$tmp/imports") == 2 ]]
echo replacement > "$tmp/data/freeapi.db"
FAKE_KEY=fixture-rotated extras/freellmapi/setup.sh >> "$tmp/log"
[[ $(wc -l < "$tmp/imports") == 3 ]]
cmp "$tmp/data/.env" "$tmp/configured"
for extra in HOST=0.0.0.0 PORT=3002 FREEAPI_DB_PATH=/wrong NODE_OPTIONS=--version; do
  echo "$extra" >> "$tmp/data/.env"
  if extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
  cp "$tmp/configured" "$tmp/data/.env"
done
if LISTENER=1234 extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
[[ $(tail -1 "$tmp/service-actions") == stop ]]
cmp "$tmp/data/.env" "$tmp/configured"
touch "$tmp/src/server/.env"
if extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
rm "$tmp/src/server/.env"
cat > "$tmp/sitecustomize.py" <<'PY'
import io, json, os, pathlib, urllib.request
def mock(req, timeout):
    import fcntl
    with_fd = os.open(pathlib.Path.home() / ".fcc", os.O_RDONLY)
    try:
        fcntl.flock(with_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        pass
    else:
        raise AssertionError("registration without a lock")
    finally:
        os.close(with_fd)
    (pathlib.Path.home() / "requested").touch()
    assert req.full_url == "http://127.0.0.1:8082/admin/api/config/apply"
    mutation = json.loads(req.data)["custom_provider"]
    pid = "custom_abcdef0123456789abcdef0123456789"
    values = mutation["values"]
    if os.getenv("UPDATE"):
        assert mutation["action"] == "update" and mutation["provider_id"] == pid
        assert "api_keys" not in values
    else:
        assert mutation["action"] == "create"
        assert values.pop("api_keys")["entries"] == [{"value": "fixture-rotated"}]
    if os.getenv("STORE"):
        provider = dict(values, provider_id=pid, api_keys=[{"value": "fixture-rotated"}])
        with (pathlib.Path.home() / ".fcc/.env").open("a") as f:
            other = {"display_name": "Other", "provider_id": "custom_0123456789abcdef0123456789abcdef"}
            f.write("FCC_CUSTOM_PROVIDERS='" + json.dumps([other, provider]) + "'\n")
    return io.BytesIO(json.dumps({"applied": True, "custom_provider_id": pid}).encode())
class Local:
    open = staticmethod(mock)
def build(*handlers):
    assert any(isinstance(h, urllib.request.ProxyHandler) and not h.proxies for h in handlers)
    assert any(isinstance(h, urllib.request.HTTPRedirectHandler) and
               h.redirect_request(None,None,None,None,None,None) is None for h in handlers)
    return Local()
urllib.request.build_opener = build
urllib.request.urlopen = lambda *a, **k: (_ for _ in ()).throw(AssertionError("used default proxies"))
PY
export WAS_ACTIVE=1 FAKE_KEY=fixture-rotated  # registration checks the running service
if FAKE_KEY=fixture-other extras/freellmapi/setup.sh --check >> "$tmp/log" 2>&1; then exit 1; fi
if FAKE_KEY=fixture-other extras/freellmapi/register-fcc.sh >> "$tmp/log" 2>&1; then exit 1; fi
sed -i 's/^PORT=3001$/PORT=3999/' "$tmp/data/.env"
if extras/freellmapi/setup.sh --check >> "$tmp/log" 2>&1; then exit 1; fi
cp "$tmp/configured" "$tmp/data/.env"
[[ ! -e $tmp/requested && ! -e $tmp/routed ]]
if LISTENER=1234 extras/freellmapi/register-fcc.sh >> "$tmp/log" 2>&1; then exit 1; fi
if DROPIN=/example/override.conf extras/freellmapi/setup.sh --check 2>/dev/null; then exit 1; fi
cp -a "$tmp/data" "$tmp/other-data"
if FREELLMAPI_DATA="$tmp/other-data" extras/freellmapi/register-fcc.sh >> "$tmp/log" 2>&1; then exit 1; fi
if FREELLMAPI_DIR="$tmp/other-src" extras/freellmapi/setup.sh --check >> "$tmp/log" 2>&1; then exit 1; fi
if FCC_LISTENER=1234 extras/freellmapi/register-fcc.sh >> "$tmp/log" 2>&1; then exit 1; fi
touch "$FREELLMAPI_DIR/changed-build"
if extras/freellmapi/setup.sh --check >> "$tmp/log" 2>&1; then exit 1; fi
if extras/freellmapi/register-fcc.sh >> "$tmp/log" 2>&1; then exit 1; fi
rm "$FREELLMAPI_DIR/changed-build"
[[ ! -e $tmp/requested ]]
cp "$tmp/.fcc/.env" "$tmp/before-register"
for invalid in '{}' '"bad"' '[12]' '[{}]'; do
  cp "$tmp/before-register" "$tmp/.fcc/.env"
  echo "FCC_CUSTOM_PROVIDERS='$invalid'" >> "$tmp/.fcc/.env"
  if extras/freellmapi/register-fcc.sh >> "$tmp/log" 2>&1; then exit 1; fi
  [[ ! -e $tmp/requested ]]
done
mv "$tmp/before-register" "$tmp/.fcc/.env"
if extras/freellmapi/register-fcc.sh >> "$tmp/log" 2>&1; then exit 1; fi
[[ -e $tmp/requested && ! -e $tmp/routed ]]
rm "$tmp/requested"
mkdir "$tmp/other-fcc"
cp "$tmp/.fcc/.env" "$tmp/other-fcc/.env"
for cmd in setup register-fcc; do
  if FCC_HOME="$tmp/other-fcc" STORE=1 "extras/freellmapi/$cmd.sh" >"$tmp/refused" 2>&1; then exit 1; fi
  grep -q 'default FCC home' "$tmp/refused"
done
cmp "$tmp/other-fcc/.env" "$tmp/.fcc/.env"
STORE=1 extras/freellmapi/register-fcc.sh >> "$tmp/log"
[[ -e $tmp/routed ]]
rm "$tmp/routed" "$tmp/requested"
sed -i 's|127.0.0.1:3001|127.0.0.1:3999|' "$tmp/.fcc/.env"
if UPDATE=1 extras/freellmapi/register-fcc.sh >> "$tmp/log" 2>&1; then exit 1; fi
[[ ! -e $tmp/routed && ! -e $tmp/requested ]]
sed -i 's|127.0.0.1:3999|127.0.0.1:3001|;s/fixture-rotated/another-key/g' "$tmp/.fcc/.env"
if UPDATE=1 extras/freellmapi/register-fcc.sh >> "$tmp/log" 2>&1; then exit 1; fi
[[ ! -e $tmp/routed && ! -e $tmp/requested ]]
sed -i 's/another-key/fixture-rotated/g' "$tmp/.fcc/.env"
if FCC_URL=http://127.0.0.1:8899 extras/freellmapi/register-fcc.sh >> "$tmp/log" 2>&1; then exit 1; fi
[[ ! -e $tmp/routed && ! -e $tmp/requested ]]
sed -i 's/"model_ids": \[/"model_ids": ["my-custom-model", /' "$tmp/.fcc/.env"
FCC_DIAG_CACHE="$HOME/foreign" FCC_URL=http://localhost:8082/ UPDATE=1 STORE=1 extras/freellmapi/register-fcc.sh >> "$tmp/log"
[[ -e $tmp/requested && -e $tmp/routed ]]
tail -1 "$tmp/.fcc/.env" | grep -q my-custom-model
! grep -q 'fixture-' "$tmp/log" || exit 1
echo 'provider setup: ok'
