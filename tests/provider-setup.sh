#!/usr/bin/env bash
# Exercise the optional router without installing software or contacting an API.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME=$tmp PATH="$tmp/bin:$(getconf PATH)" FREELLMAPI_DIR="$tmp/src" FREELLMAPI_DATA="$tmp/data"
export FCC_LANG=en PYTHONPATH=$tmp FCC_URL=http://127.0.0.1:8082
mkdir -p "$tmp"/{bin,src/.git,src/server,.fcc,.local/bin}
for stub in npm systemctl sleep; do ln -s /bin/true "$tmp/bin/$stub"; done
printf '#!/bin/sh\necho fixture-unified\n' > "$tmp/bin/node"
cat > "$tmp/bin/python3" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == -c && $2 == */health* ]]; then exit "${HEALTH:-0}"; fi
for arg; do [[ $arg != fixture-* ]] || exit 99; done
exec /usr/bin/python3 "$@"
STUB
printf '#!/bin/sh\ntouch "$HOME/routed"\n' > "$tmp/.local/bin/fcc-diag"
chmod +x "$tmp/bin/"{node,python3} "$tmp/.local/bin/fcc-diag"
cat > "$tmp/.fcc/.env" <<'ENV'
NVIDIA_NIM_API_KEY='[{"value":"fixture-nim"}]'
OPENROUTER_API_KEY=fixture-legacy,unused
EXTRA=$(touch "$HOME/unsafe")
FCC_CUSTOM_PROVIDERS='[{"display_name":"Other","provider_id":"custom_0123456789abcdef0123456789abcdef"}]'
ENV
extras/freellmapi/setup.sh > "$tmp/log"
[[ ! -e $tmp/unsafe ]]
grep -qF "EnvironmentFile=$tmp/data/.env" "$tmp/.config/systemd/user/freellmapi.service"
cfg=$tmp/data/freellmapi.config.json
[[ $(stat -c %a "$cfg") == 600 ]]
grep -qF '"key": "fixture-nim"' "$cfg"
grep -qF '"key": "fixture-legacy"' "$cfg"
cp "$tmp/data/.env" "$tmp/before"
if HEALTH=1 extras/freellmapi/setup.sh >> "$tmp/log" 2>&1; then exit 1; fi
cmp "$tmp/data/.env" "$tmp/before"
cat > "$tmp/sitecustomize.py" <<'PY'
import io, json, os, pathlib, urllib.request
def mock(req, timeout):
    assert req.full_url == "http://127.0.0.1:8082/admin/api/config/apply"
    mutation = json.loads(req.data)["custom_provider"]
    if os.getenv("STORE"):
        with (pathlib.Path.home() / ".fcc/.env").open("a") as f:
            f.write("FCC_CUSTOM_PROVIDERS='[{\"display_name\":\"FreeLLMAPI\",\"provider_id\":\"custom_0123456789abcdef0123456789abcdef\"}]'\n")
    return io.BytesIO(b'{"applied":true}')
urllib.request.urlopen = mock
PY
if extras/freellmapi/register-fcc.sh >> "$tmp/log" 2>&1; then exit 1; fi
[[ ! -e $tmp/routed ]]
STORE=1 extras/freellmapi/register-fcc.sh >> "$tmp/log"
[[ -e $tmp/routed ]]
! grep -q 'fixture-' "$tmp/log" || exit 1
echo 'provider setup: ok'
