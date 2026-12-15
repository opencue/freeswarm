#!/usr/bin/env bash
# Register the local FreeLLMAPI router as an FCC custom provider ("FreeLLMAPI"), then let
# fcc-diag --auto put its tool-capable models into the routing chain. Needs FCC >= 6.19
# (custom providers); older servers accept the request but store nothing.
# Re-running updates the existing entry instead of adding a second one.
set -euo pipefail
script=$(realpath -e -- "$0")
[[ $script == /* ]] || exit 1
HERE=${script%/*}
BIN=${FCC_BIN_DIR:-${FREESWARM_BIN:-$HOME/.local/bin}}
[[ -x $BIN/fcc-diag ]] || { echo 'Install fcc-diag before registering a provider' >&2; exit 1; }
# Serialize lookup, create/update and readback for this FCC configuration.
# Only the default FCC service owns ~/.fcc/.env. Don't mutate a different
# server or use an endpoint-specific cache for the post-registration probe.
case ${FCC_URL:-http://127.0.0.1:8082} in
  http://127.0.0.1:8082|http://127.0.0.1:8082/|http://localhost:8082|http://localhost:8082/) ;;
  *) echo 'Registration requires the local FCC service on port 8082' >&2; exit 1 ;;
esac
[[ -z ${FCC_HOME:-} || $FCC_HOME == "$HOME/.fcc" || $FCC_HOME -ef $HOME/.fcc ]] ||
  { echo 'Registration requires the default FCC home ~/.fcc' >&2; exit 1; }
export FCC_HOME="$HOME/.fcc"
export FCC_URL=http://127.0.0.1:8082
unset FCC_DIAG_CACHE
exec 8< "$FCC_HOME"
flock -w 60 8 || { echo 'FCC registration already in progress' >&2; exit 1; }
"$HERE/setup.sh" --check || { echo 'FreeLLMAPI service does not own a healthy loopback listener' >&2; exit 1; }
python3 -I - "$HERE/../../bin/fcc-diag" <<'PY'
import json, os, re, runpy, sys, urllib.request
data = os.environ.get("FREELLMAPI_DATA", os.path.expanduser("~/.freellmapi"))
m = re.search(r"^FREELLMAPI_KEY=(.*)$", open(os.path.join(data, ".env")).read(), re.M)
if not m or not m.group(1).strip():
    sys.exit("no FREELLMAPI_KEY in .env — run setup.sh first")
fcc = os.environ["FCC_URL"]
diag = runpy.run_path(sys.argv[1])
def stored():
    rows = json.loads(diag["env_values"]().get("FCC_CUSTOM_PROVIDERS") or "[]")
    if not isinstance(rows, list) or any(
        not isinstance(row, dict) or not all(isinstance(row.get(k), str) and row[k].strip()
                                             for k in ("display_name", "provider_id")) for row in rows
    ):
        sys.exit("Invalid FCC_CUSTOM_PROVIDERS; resolve in FCC admin first")
    return [d for d in rows if d["display_name"] == diag["FREELLMAPI_NAME"]]
existing = stored()
if len(existing) > 1 or (existing and not existing[0].get("provider_id")):
    sys.exit("Resolve invalid or duplicate FreeLLMAPI entries in FCC admin first")
values = {"display_name": diag["FREELLMAPI_NAME"], "base_url": diag["FREELLMAPI_URL"],
          "api_format": diag["FREELLMAPI_FORMAT"],
          "model_ids": ["auto", "gpt-oss-120b", "qwen3.6-27b", "llama-3.3-70b",
                        "glm-5.3-flash", "qwen3.5-397b"]}
# A new provider takes its key as {"revision": null, "entries": [...]}; an update keeps the
# saved key (changing it needs the revision the Admin UI holds, so do that in /admin).
if existing:
    provider = existing[0]
    if any(provider.get(k) != values[k] for k in ("base_url", "api_format")):
        sys.exit("Different provider named FreeLLMAPI; resolve the conflict in FCC admin first")
    if diag["first_key"](provider.get("api_keys")) != m.group(1).strip():
        sys.exit("Refresh the saved FreeLLMAPI key in FCC admin before rerouting")
    models = provider.get("model_ids")
    if not isinstance(models, list) or not all(isinstance(m, str) and m.strip() for m in models):
        sys.exit("Invalid saved FreeLLMAPI models; review the entry in FCC admin first")
    values["model_ids"] = models
    mutation = {"action": "update", "provider_id": existing[0]["provider_id"], "values": values}
else:
    keys = {"revision": None, "entries": [{"value": m.group(1).strip()}]}
    mutation = {"action": "create", "values": dict(values, api_keys=keys)}
req = urllib.request.Request(fcc + "/admin/api/config/apply",
                             data=json.dumps({"values": {}, "custom_provider": mutation}).encode(),
                             headers={"Content-Type": "application/json"})
if not diag["listener_pid"]("fcc-server", 8082):
    sys.exit("Start the fcc-server user service before registration; unverified listener")
d = json.load(diag["direct_request"](req, timeout=20))
saved = stored()
expected_id = existing[0]["provider_id"] if existing else d.get("custom_provider_id")
if (d.get("applied") is not True or d.get("errors") or len(saved) != 1 or not expected_id
        or saved[0].get("provider_id") != expected_id
        or any(saved[0].get(k) != v for k, v in values.items())):
    sys.exit("FCC did not store FreeLLMAPI — check the admin UI and FCC version (>=6.19)")
if diag["first_key"](saved[0].get("api_keys")) != m.group(1).strip():
    sys.exit("Refresh the saved FreeLLMAPI key in FCC admin before rerouting")
print("FreeLLMAPI registered")
PY
exec 8<&-
"$BIN/fcc-diag" --auto
