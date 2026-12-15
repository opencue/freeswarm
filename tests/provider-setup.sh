#!/usr/bin/env bash
# Exercise the optional router without installing software or contacting an API.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME=$tmp PATH="$tmp/bin:$(getconf PATH)" FREELLMAPI_DIR="$tmp/src" FREELLMAPI_DATA="$tmp/data"
export FCC_LANG=en PYTHONPATH=$tmp FCC_URL=http://127.0.0.1:8082 FCC_BIN_DIR=$tmp/custom
mkdir -p "$tmp"/{bin,src/.git,src/server,.fcc,custom}
for stub in systemctl sleep; do ln -s /bin/true "$tmp/bin/$stub"; done
printf '#!/bin/sh\ntouch "$HOME/built"\n' > "$tmp/bin/npm"
cat > "$tmp/bin/git" <<'STUB'
#!/usr/bin/env bash
[[ $1 == -C && $2 == "$FREELLMAPI_DIR" ]] || exit 1
case $3 in
  remote) echo "${ORIGIN:-https://github.com/tashfeenahmed/freellmapi.git}" ;;
  rev-parse) echo "${REV:-dc8228cd45f498ffe37f20920af480207cc3745e}" ;;
  status) echo "${DIRTY:-}" ;;
  *) exit 1 ;;
esac
STUB
cat > "$tmp/bin/node" <<'STUB'
#!/usr/bin/env bash
set -eu
[[ $* != *fixture-* ]] || exit 99
if [[ $1 == --input-type=module ]]; then
  /usr/bin/python3 -I -c 'import json,sys; c=json.load(sys.stdin); assert [e["key"] for e in c["keys"]]==["fixture-nim","fixture-legacy"] and c["admin"]["password"]'
  [[ ! -e $HOME/reject-import ]] || exit 1
  echo imported >> "$HOME/imports"
  echo db > "$FREEAPI_DB_PATH"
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
if [[ $1 == -c && $2 == */health* ]]; then exit "${HEALTH:-0}"; fi
for arg; do [[ $arg != fixture-* ]] || exit 99; done
exec /usr/bin/python3 "$@"
STUB
printf '#!/bin/sh\ntouch "$HOME/routed"\n' > "$FCC_BIN_DIR/fcc-diag"
chmod +x "$tmp/bin/"{node,openssl,python3,git,npm} "$FCC_BIN_DIR/fcc-diag"
cat > "$tmp/.fcc/.env" <<'ENV'
NVIDIA_NIM_API_KEY='[{"value":"fixture-nim"}]'
OPENROUTER_API_KEY=fixture-legacy,unused
EXTRA=$(touch "$HOME/unsafe")
FCC_CUSTOM_PROVIDERS='[{"display_name":"Other","provider_id":"custom_0123456789abcdef0123456789abcdef"}]'
ENV
for bad in ORIGIN=wrong REV=wrong DIRTY=modified; do
  if env "$bad" extras/freellmapi/setup.sh > "$tmp/log" 2>&1; then exit 1; fi
  [[ ! -e $tmp/built ]]
done
if RNG_FAIL=1 extras/freellmapi/setup.sh > "$tmp/log" 2>&1; then exit 1; fi
[[ ! -f $tmp/data/.env && ! -e $tmp/data/freellmapi.config.json ]]
touch "$tmp/reject-import"
if extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
[[ ! -e $tmp/data/freellmapi.config.json && ! -e $tmp/imports ]]
rm "$tmp/reject-import"
[[ $(stat -c %a "$tmp/data/.env") == 600 ]]
cp "$tmp/data/.env" "$tmp/before"
if HEALTH=1 extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
cmp "$tmp/data/.env" "$tmp/before"
[[ ! -e $tmp/data/freellmapi.config.json && ! -e $tmp/unsafe ]]
grep -qF "EnvironmentFile=$tmp/data/.env" "$tmp/.config/systemd/user/freellmapi.service"
FAKE_KEY=fixture-rotated extras/freellmapi/setup.sh >> "$tmp/log"
[[ -s $tmp/imports && ! -e $tmp/data/freellmapi.config.json ]]
! grep -R -qE 'fixture-(nim|legacy)' "$tmp/data" || exit 1
grep -qx 'FREELLMAPI_KEY=fixture-rotated' "$tmp/data/.env"
[[ $(grep -c '^FREELLMAPI_KEY=' "$tmp/data/.env") == 1 ]]
cat > "$tmp/sitecustomize.py" <<'PY'
import io, json, os, pathlib, urllib.request
def mock(req, timeout):
    (pathlib.Path.home() / "requested").touch()
    assert req.full_url == "http://127.0.0.1:8082/admin/api/config/apply"
    mutation = json.loads(req.data)["custom_provider"]
    pid = "custom_0123456789abcdef0123456789abcdef"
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
            f.write("FCC_CUSTOM_PROVIDERS='" + json.dumps([provider]) + "'\n")
    return io.BytesIO(json.dumps({"applied": True, "custom_provider_id": pid}).encode())
urllib.request.urlopen = mock
PY
if extras/freellmapi/register-fcc.sh >> "$tmp/log" 2>&1; then exit 1; fi
[[ ! -e $tmp/routed ]]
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
UPDATE=1 STORE=1 extras/freellmapi/register-fcc.sh >> "$tmp/log"
[[ -e $tmp/routed ]]
! grep -q 'fixture-' "$tmp/log" || exit 1
echo 'provider setup: ok'
