#!/usr/bin/env bash
# A single slot, local fake models and an isolated long acceptance check.
set -euo pipefail
worker=$(realpath "$(dirname "$0")/../bin/fcc-worker")
tmp=$(mktemp -d)
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs"
export FCC_BIN_DIR="$tmp" FCC_CLAUDE_BIN="$tmp/model" FCC_DIAG_CACHE="$tmp/diag.json"
export FCC_MAX_ACTIVE=1 FCC_FREE_RETRIES=0 FCC_CHECK_TIMEOUT=30 FCC_STALL=20
unset TMUX TMUX_PANE
cleanup() {
  "$worker" stop all >/dev/null 2>&1 || :
  rm -rf -- "$tmp"
}
trap cleanup EXIT
mkdir "$tmp"/{.fcc,first,other}
ln -s /bin/true "$tmp/systemctl"
ln -s /bin/false "$tmp/systemd-run"
ln -s /bin/true "$tmp/tmux"
ln -s /bin/false "$tmp/fcc-serverstate"
printf '{"providers":{"a":{"retry":true}}}\n' > "$tmp/.fcc/serverstate.json"
(
  export HELPERS=$tmp
  source <(sed -n '/^max_workers() {/,/^# Per-provider slots/p' "$worker")
  provider_backing_off a
  touch -d '2 minutes ago' "$tmp/.fcc/serverstate.json"
  if provider_backing_off a; then echo 'stale backoff' >&2; exit 1; fi
)
printf '{"ts":%s,"states":{"a/one":{"state":"ok"}}}\n' "$(date +%s)" > "$FCC_DIAG_CACHE"
cat > "$tmp/model" <<'STUB'
#!/usr/bin/env bash
set -eu
read -r task
echo '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"read","name":"Read"}]}}'
for _ in {1..120}; do [[ ! -e hold ]] && break; sleep .1; done
echo '{"type":"result","is_error":false,"result":"ok"}'
STUB
chmod +x "$tmp/model"
until_file() {
  for _ in {1..100}; do [[ -e $1 ]] && return; sleep .1; done
  echo "Timed out: $1" >&2; return 1
}
cd "$tmp/first"
touch hold
id=$("$worker" run -k lean -d . -n first -a read -c 'echo checking; sleep 25' example)
first=$FCC_WORKER_DIR/$id
until_file "$first/active"
cd "$tmp/other"
q=$("$worker" run -k lean -d . -n queued -a read example)
until_file "$FCC_WORKER_DIR/$q/queued"
[[ ! -e $FCC_WORKER_DIR/$q/active ]]
"$worker" stop "$q" >/dev/null
until_file "$FCC_WORKER_DIR/$q/exit"
grep -qx 130 "$FCC_WORKER_DIR/$q/exit"
rm "$tmp/first/hold"
until_file "$first/check.log"
# The model's slot is free even though its check has not completed.
second=$("$worker" run -k lean -d . -n admitted -a read example)
until_file "$FCC_WORKER_DIR/$second/exit"
grep -qx 0 "$FCC_WORKER_DIR/$second/exit"
[[ ! -e $first/exit ]]
"$worker" stop "$id" >/dev/null
until_file "$first/exit"
grep -qx 130 "$first/exit"
retry=$("$worker" retry "$id")
grep -Fxq "dir=$tmp/first" "$FCC_WORKER_DIR/$retry/meta"
until_file "$FCC_WORKER_DIR/$retry/check.log"
"$worker" stop "$retry" >/dev/null
until_file "$FCC_WORKER_DIR/$retry/exit"
grep -qx 130 "$FCC_WORKER_DIR/$retry/exit"
echo 'scheduler: ok'
