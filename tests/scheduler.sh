#!/usr/bin/env bash
# A single slot, local fake models and an isolated long acceptance check.
set -euo pipefail
worker=$(realpath "$(dirname "$0")/../bin/fcc-worker")
tmp=$(mktemp -d)
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs"
export FCC_BIN_DIR="$tmp" FCC_CLAUDE_BIN="$tmp/model" FCC_DIAG_CACHE="$tmp/diag.json"
export FCC_MAX_LOAD_PER_CPU=0 FCC_MIN_FREE_MB=0 FCC_MAX_ACTIVE=1 FCC_FREE_RETRIES=0 FCC_CHECK_TIMEOUT=30 FCC_STALL=20
unset TMUX TMUX_PANE FCC_URL FCC_HOME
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
printf '{"providers":{"a":{"retry":true},"quiet":{"last":null,"ok":0,"429":0}}}\n' > "$tmp/.fcc/serverstate.json"
(
  export HELPERS=$tmp
  source <(sed -n '/^max_workers() {/,/^# Per-provider slots/p' "$worker")
  provider_backing_off a
  # Ignore malformed provider statistics without losing configured limits.
  printf '{"providers":{"a":{"retry":true},"quiet":null,"bad":{"429":"?"}}}\n' > "$tmp/.fcc/serverstate.json"
  [[ " $(FCC_MAX_ACTIVE=6 FCC_MAX_CEREBRAS=2 provider_caps) " == *' cerebras=2 '* ]]
  if provider_backing_off quiet; then echo 'backoff without throttling' >&2; exit 1; fi
  touch -d '2 minutes ago' "$tmp/.fcc/serverstate.json"
  if provider_backing_off a; then echo 'stale backoff' >&2; exit 1; fi
  printf 'PROVIDER_MAX_CONCURRENCY = "1" \r\n' > "$tmp/.fcc/.env"
  [[ $(FCC_MAX_WORKERS=6 max_workers) == 1 ]]
  [[ " $(FCC_MAX_CEREBRAS=3 provider_caps) " == *' cerebras=1 '* ]]
  echo "PROVIDER_MAX_CONCURRENCY='2'" > "$tmp/.fcc/.env"
  [[ $(max_workers) == 2 && $(FCC_MAX_WORKERS=1 max_workers) == 1 ]]
  rm "$tmp/.fcc/.env"
)
printf '{"ts":%s,"healthy":["a/one"],"states":{"a/one":{"state":"ok"}}}\n' "$(date +%s)" > "$FCC_DIAG_CACHE"
# Even if a queued retry has lost its model hint, the configured default
# isn't a fresh candidate when it already failed.
(
  export ROOT=$tmp/isolated HELPERS=$tmp FCC_ROUTE_ID=local route_home=$tmp/route
  mkdir -p "$ROOT/job" "$route_home"
  echo MODEL=a/one > "$route_home/.env"
  echo model= > "$ROOT/job/meta"
  source <(sed -n '/^meta_get() {/,/^# UI language:/p' "$worker")
  if claim_slot "$ROOT/job" a/one; then echo 'reserved the failed default' >&2; exit 1; fi
  [[ ! -e $ROOT/job/active ]]
  mkdir "$ROOT/.checks"
  printf 'model=a/one\npinned=1\n' > "$ROOT/.checks/job.policy"
  cp "$ROOT/.checks/job.policy" "$ROOT/job/meta"
  echo model=b/two >> "$ROOT/job/meta"
  [[ $(meta_get "$ROOT/job" model) == a/one ]]
  sed -i '/^pinned=/d' "$ROOT/.checks/job.policy"
  [[ $(meta_get "$ROOT/job" model) == a/one ]]
  meta_set "$ROOT/job" model b/two
  echo model=claude >> "$ROOT/job/meta"
  [[ $(meta_get "$ROOT/job" model) == b/two ]]
)
cat > "$tmp/model" <<'STUB'
#!/usr/bin/env bash
set -eu
if [[ -f guard ]]; then touch "$HOME/ran-on-replacement"; exit 1; fi
if [[ -n ${ANTHROPIC_BASE_URL:-} && -n ${ANTHROPIC_CUSTOM_HEADERS:-} ]]; then exit 67; fi
read -r task
if [[ $task == *default-only* && ( " $* " == *' --model '* || " $* " == *' -m '* ) ]]; then exit 64; fi
if [[ $task == *headers-write* ]]; then touch written; fi
if [[ $PWD == */mixed && -z ${ANTHROPIC_BASE_URL:-} ]]; then touch taken-over; fi
if [[ $PWD == */fallback && $task != *HANDOFF* ]]; then
  printf '{"ts":%s,"states":{"b/two":{"state":"ok"}}}\n' "$(date +%s)" > "$FCC_DIAG_CACHE"
  exit 1
fi
echo '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"read","name":"Read"}]}}'
for _ in {1..120}; do [[ ! -e hold ]] && break; sleep .1; done
if [[ -f reject-moved ]]; then echo called >> "$HOME/moved-calls"; exit 1; fi
echo '{"type":"result","is_error":false,"result":"ok"}'
STUB
chmod +x "$tmp/model"
ln -s "$tmp/model" "$tmp/fcc-codex"
mkdir "$tmp/cli"
for cmd in bash mkdir realpath stat paste fcc-codex; do ln -s "$(type -P "$cmd")" "$tmp/cli/$cmd"; done
if PATH="$tmp/cli" "$worker" run -e codex -F off -d "$tmp" no-cli > "$tmp/missing" 2>&1; then exit 1; fi
grep -q 'Codex CLI are required' "$tmp/missing"
ln -s /bin/true "$tmp/codex"
until_file() {
  for _ in {1..100}; do [[ -e $1 ]] && return; sleep .1; done
  echo "Timed out: $1" >&2; return 1
}
cd "$tmp/first"
if "$worker" run -k lean -d . -a read -R $'role\nkind=task\ntakeover=on' example 2>"$tmp/bad-role"; then exit 1; fi
grep -q 'invalid control character' "$tmp/bad-role"
for access in read write; do
  job=$(ANTHROPIC_CUSTOM_HEADERS='X-Test: secret' "$worker" run -F off -d . -a "$access" -n "headers-$access" "headers-$access")
  until_file "$FCC_WORKER_DIR/$job/exit"
  grep -qx 0 "$FCC_WORKER_DIR/$job/exit"
done
for fault in edit replace link cost target engine; do
  touch hold
  job=$("$worker" run -k lean -d . -n "tamper-$fault" -a read -c 'exit 1' example)
  dir=$FCC_WORKER_DIR/$job
  until_file "$dir/child"
  echo 'exit 0' > forged
  case $fault in
    edit) cat forged > "$dir/check.sh" ;;
    replace) mv forged "$dir/check.sh" ;;
    link) ln -sfnT "$PWD/forged" "$dir/check.sh" ;;
    cost) printf 'kind=task\ntakeover=on\n' >> "$dir/meta" ;;
    target) printf 'dir=%s\ndir_id=%s\n' "$tmp/other" "$(stat -c '%d:%i' "$tmp/other")" >> "$dir/meta" ;;
    engine) echo engine=codex >> "$dir/meta" ;;
  esac
  rm hold
  until_file "$dir/exit"
  grep -qx 3 "$dir/exit"
  grep -qx 'check_result=error' "$dir/meta"
  if "$worker" retry "$job" 2>/dev/null; then exit 1; fi
done
# A manual retry without an acceptance command also keeps its launch policy.
job=$("$worker" run -k lean -d . -n saved-policy -a read example)
until_file "$FCC_WORKER_DIR/$job/exit"
printf 'kind=task\ntakeover=on\n' >> "$FCC_WORKER_DIR/$job/meta"
if "$worker" retry "$job" 2>/dev/null; then exit 1; fi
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
[[ $("$worker" result "$q") == *stopped* ]]
# Even writers without -c must remain bound to the tree at submission.
mkdir "$tmp"/{queued-writer,another-tree}
touch "$tmp"/{queued-writer,another-tree}/guard
for engine in claude codex; do
  job=$("$worker" run -k lean -e "$engine" -a write -d "$tmp/queued-writer" -n "queued-$engine" example)
  until_file "$FCC_WORKER_DIR/$job/queued"
done
mv "$tmp/queued-writer" "$tmp/queued-original"
ln -s "$tmp/another-tree" "$tmp/queued-writer"
rm "$tmp/first/hold"
until_file "$first/check.log"
for dir in "$FCC_WORKER_DIR"/*-queued-{claude,codex}-*; do
  until_file "$dir/exit"
  grep -qx 2 "$dir/exit"
  grep -qx reason=task-directory "$dir/meta"
  if "$worker" retry "${dir##*/}" 2>/dev/null; then exit 1; fi
done
[[ ! -e $HOME/ran-on-replacement ]]
# The model's slot is free even though its check has not completed.
second=$("$worker" run -k lean -d . -n admitted -a read example)
until_file "$FCC_WORKER_DIR/$second/exit"
grep -qx 0 "$FCC_WORKER_DIR/$second/exit"
[[ ! -e $first/exit ]]
"$worker" stop "$id" >/dev/null
until_file "$first/exit"
grep -qx 130 "$first/exit"
grep -qx 'check_result=stopped' "$first/meta"
grep -q 'check .*reason=stopped' "$first/attempts.log"
[[ $(grep -c 'lane=' "$first/attempts.log") == 1 ]]
grep -q 'lane=fcc reason=ok' "$first/attempts.log"
[[ $("$worker" result "$id") == *stopped* ]]
retry=$("$worker" retry "$id")
grep -Fxq "dir=$tmp/first" "$FCC_WORKER_DIR/$retry/meta"
until_file "$FCC_WORKER_DIR/$retry/check.log"
"$worker" stop "$retry" >/dev/null
until_file "$FCC_WORKER_DIR/$retry/exit"
grep -qx 130 "$FCC_WORKER_DIR/$retry/exit"

# Limit check output while a noisy command is still running, not only on exit.
job=$("$worker" run -k lean -d . -n noisy -a read -c 'printf "%0800000d" 0; echo END; sleep 2; exit 9' example)
dir=$FCC_WORKER_DIR/$job
until_file "$dir/check.log"
sleep .5
(( $(stat -c %s "$dir/check.log") <= 65536 ))
until_file "$dir/exit"
grep -q 'check code=9' "$dir/attempts.log"
[[ $(tail -c 4 "$dir/check.log") == END ]]
job=$(FCC_CHECK_TIMEOUT=1 "$worker" run -k lean -d . -n timeout -a read -c 'sleep 10' example)
until_file "$FCC_WORKER_DIR/$job/exit"
grep -q 'reason=check-error' "$FCC_WORKER_DIR/$job/attempts.log"
job=$("$worker" run -k lean -d . -n fail -a read -c 'exit 124' example)
until_file "$FCC_WORKER_DIR/$job/exit"
grep -qx 'check_result=fail' "$FCC_WORKER_DIR/$job/meta"
touch hold
job=$("$worker" run -k lean -d . -n missing -a read -c 'exit 0' example)
until_file "$FCC_WORKER_DIR/$job/active"
rm "$FCC_WORKER_DIR/$job/check.sh" hold
until_file "$FCC_WORKER_DIR/$job/exit"
grep -qx 3 "$FCC_WORKER_DIR/$job/exit"
grep -qx 'check_result=error' "$FCC_WORKER_DIR/$job/meta"
if "$worker" retry "$job" 2>/dev/null; then exit 1; fi

# A mixed worker can still be manually taken over during a local check.
# Both lanes use the same local stub, with no API calls.
mkdir "$tmp/mixed"
job=$("$worker" run -d "$tmp/mixed" -n mixed -c 'test -f taken-over || sleep 25; test -f taken-over' example)
dir=$FCC_WORKER_DIR/$job
until_file "$dir/check.started"
"$worker" takeover "$job" >/dev/null
until_file "$dir/exit"
grep -qx 'takeover_reason=manual' "$dir/meta"
grep -q 'check .*reason=manual' "$dir/attempts.log"
grep -qx 'check_result=pass' "$dir/meta"
grep -qx 0 "$dir/exit"

# Throttling for the first poll, not the fourth second, still buys time.
mkdir "$tmp/throttled"
touch "$tmp/throttled/hold" "$tmp/.fcc/serverstate.json"
job=$(FCC_STALL=4 FCC_BACKOFF_MAX=2 "$worker" run -k lean -d "$tmp/throttled" -n early -a read example)
dir=$FCC_WORKER_DIR/$job
until_file "$dir/child"
for _ in {1..35}; do grep -q 'backoff provider=a' "$dir/attempts.log" 2>/dev/null && break; sleep .1; done
grep -q 'backoff provider=a' "$dir/attempts.log"
echo '{}' > "$tmp/.fcc/serverstate.json"
# Cross the original stall deadline before releasing the fake provider.
deadline=$(( $(stat -c %Y "$dir/out.json") + 5 ))
while (( $(date +%s) < deadline )); do sleep .1; done
[[ ! -e $dir/exit ]]
kill -0 "$(<"$dir/child")"
rm "$tmp/throttled/hold"
until_file "$dir/exit"
grep -qx 0 "$dir/exit"

# If the task path no longer names the original tree, do not check or
# retry in its replacement.
mkdir "$tmp/task" "$tmp/replacement"
touch "$tmp/task/hold" "$tmp/replacement/wrong-tree"
job=$("$worker" run -k lean -d "$tmp/task" -n moved -a read -c 'test -f wrong-tree' example)
until_file "$FCC_WORKER_DIR/$job/child"
mv "$tmp/task" "$tmp/original-dir"
ln -s "$tmp/replacement" "$tmp/task"
rm "$tmp/original-dir/hold"
until_file "$FCC_WORKER_DIR/$job/exit"
grep -qx 3 "$FCC_WORKER_DIR/$job/exit"
grep -qx 'check_result=error' "$FCC_WORKER_DIR/$job/meta"
if "$worker" retry "$job" 2>/dev/null; then exit 1; fi

# A failed first attempt must not trigger a retry or paid takeover on a
# replacement tree. All engines in this fixture use the same local stub.
mkdir "$tmp/changed"
touch "$tmp/changed"/{hold,reject-moved} "$tmp/replacement/reject-moved"
printf '{"ts":%s,"healthy":["a/one","b/two"],"states":{"a/one":{"state":"ok"},"b/two":{"state":"ok"}}}\n' "$(date +%s)" > "$FCC_DIAG_CACHE"
job=$(FCC_FREE_RETRIES=1 "$worker" run -d "$tmp/changed" -n changed -c true example)
until_file "$FCC_WORKER_DIR/$job/child"
mv "$tmp/changed" "$tmp/changed-original"
ln -s "$tmp/replacement" "$tmp/changed"
rm "$tmp/changed-original/hold"
until_file "$FCC_WORKER_DIR/$job/exit"
grep -qx 3 "$FCC_WORKER_DIR/$job/exit"
grep -qx 'check_result=error' "$FCC_WORKER_DIR/$job/meta"
[[ $(wc -l < "$tmp/moved-calls") == 1 ]]
if grep -qx phase=claude "$FCC_WORKER_DIR/$job/meta"; then exit 1; fi

# Failed unchecked writer: no retry, takeover or manual rerun on another path.
mkdir "$tmp/unchecked"
touch "$tmp/unchecked"/{hold,reject-moved}
job=$(FCC_FREE_RETRIES=1 "$worker" run -a write -d "$tmp/unchecked" -n unchecked example)
until_file "$FCC_WORKER_DIR/$job/child"
mv "$tmp/unchecked" "$tmp/unchecked-old"
ln -s "$tmp/another-tree" "$tmp/unchecked"
rm "$tmp/unchecked-old/hold"
until_file "$FCC_WORKER_DIR/$job/exit"
grep -qx 2 "$FCC_WORKER_DIR/$job/exit"
[[ $(wc -l < "$tmp/moved-calls") == 2 && ! -e $HOME/ran-on-replacement ]]
if "$worker" retry "$job" 2>/dev/null; then exit 1; fi

# A passing check belongs to the original tree, not its replacement.
mkdir "$tmp/mid-check"
job=$("$worker" run -k lean -d "$tmp/mid-check" -n check-swap -a read -c 'sleep 2' example)
until_file "$FCC_WORKER_DIR/$job/check.started"
mv "$tmp/mid-check" "$tmp/mid-check-old"
mkdir "$tmp/mid-check"
until_file "$FCC_WORKER_DIR/$job/exit"
grep -qx 3 "$FCC_WORKER_DIR/$job/exit"
grep -qx 'check_result=error' "$FCC_WORKER_DIR/$job/meta"

# An unrouted first attempt must respect provider limits once a model is known.
export FCC_MAX_ACTIVE=2 FCC_MAX_WORKERS=1
mkdir "$tmp/fallback"
printf '{"ts":%s,"states":{"b/two":{"state":"ok"}}}\n' "$(date +%s)" > "$FCC_DIAG_CACHE"
touch hold
busy=$("$worker" run -k lean -d . -n busy -a read example)
until_file "$FCC_WORKER_DIR/$busy/active"
echo 'MODEL=a/one' > "$tmp/.fcc/.env"
echo '{}' > "$FCC_DIAG_CACHE"
fallback=$(FCC_FREE_RETRIES=1 "$worker" run -k lean -d "$tmp/fallback" -n fallback -a read example)
until_file "$FCC_WORKER_DIR/$fallback/attempts.log"
until_file "$FCC_WORKER_DIR/$fallback/queued"
grep -qx 'model=b/two' "$FCC_WORKER_DIR/$fallback/meta"
rm hold
until_file "$FCC_WORKER_DIR/$fallback/exit"
grep -qx 0 "$FCC_WORKER_DIR/$fallback/exit"
until_file "$FCC_WORKER_DIR/$busy/exit"
# A failed check followed by a cancelled, still queued retry isn't that
# retry's check result. The failed check remains in the first attempt log.
printf '{"ts":%s,"states":{"b/two":{"state":"ok"}}}\n' "$(date +%s)" > "$FCC_DIAG_CACHE"
touch hold
busy=$("$worker" run -k lean -d . -n busy-check -a read example)
until_file "$FCC_WORKER_DIR/$busy/active"
printf '{"ts":%s,"states":{"a/one":{"state":"ok"},"b/two":{"state":"slow"}}}\n' "$(date +%s)" > "$FCC_DIAG_CACHE"
job=$(FCC_FREE_RETRIES=1 "$worker" run -k lean -d "$tmp/first" -n retry-check -a read -c false example)
for _ in {1..100}; do
  grep -q 'check code=1$' "$FCC_WORKER_DIR/$job/attempts.log" 2>/dev/null && break
  sleep .1
done
grep -q 'check code=1$' "$FCC_WORKER_DIR/$job/attempts.log"
until_file "$FCC_WORKER_DIR/$job/queued"
"$worker" stop "$job" >/dev/null
until_file "$FCC_WORKER_DIR/$job/exit"
grep -qx 130 "$FCC_WORKER_DIR/$job/exit"
[[ $(grep '^check_result=' "$FCC_WORKER_DIR/$job/meta" | tail -1) == check_result= ]]
rm hold
until_file "$FCC_WORKER_DIR/$busy/exit"
# Cold cache with a known default still has a per-provider cap.
echo '{}' > "$FCC_DIAG_CACHE"
touch hold
busy=$("$worker" run -k lean -d . -n busy-default -a read default-only)
until_file "$FCC_WORKER_DIR/$busy/active"
grep -qx 'reserved_model=a/one' "$FCC_WORKER_DIR/$busy/meta"
echo '{"server_defaults":true,"states":{"other/model":{"state":"ok"}}}' > "$FCC_DIAG_CACHE"
job=$("$worker" run -k lean -d . -n wait-default -a read default-only)
until_file "$FCC_WORKER_DIR/$job/queued"
[[ ! -e $FCC_WORKER_DIR/$job/active ]]
rm hold
until_file "$FCC_WORKER_DIR/$job/exit"
until_file "$FCC_WORKER_DIR/$busy/exit"
grep -qx 0 "$FCC_WORKER_DIR/$job/exit"
grep -qx 0 "$FCC_WORKER_DIR/$busy/exit"
# FCC_WORKER_DIR outside ~/.fcc, a manual server and no existing config.
mkdir "$tmp/empty"
job=$(HOME=$tmp/empty "$worker" run -k lean -d . -n fresh-home -a read example)
until_file "$FCC_WORKER_DIR/$job/exit"
grep -qx 0 "$FCC_WORKER_DIR/$job/exit"
# A shared explicit diagnostic cache must not send a different server
# straight to paid takeover or tell it which model to run.
ln -s /bin/true "$tmp/curl"
printf '{"ts":%s,"healthy":[],"states":{"wrong/one":{"state":"ok"}}}\n' "$(date +%s)" > "$FCC_DIAG_CACHE"
echo MODEL=wrong/default > "$tmp/.fcc/.env"
job=$(FCC_URL=http://127.0.0.1:9999 "$worker" run -d . -n isolated -a read example)
until_file "$FCC_WORKER_DIR/$job/exit"
grep -q 'lane=fcc reason=ok' "$FCC_WORKER_DIR/$job/attempts.log"
if grep -q '^model=wrong' "$FCC_WORKER_DIR/$job/meta"; then exit 1; fi
endpoint=$(sed -n 's/^endpoint=//p' "$FCC_WORKER_DIR/$job/meta")
printf '{"ts":%s,"endpoint":"%s","healthy":[],"states":{"wrong/old":{"state":"ok"}}}\n' "$(date +%s)" "$endpoint" > "$FCC_DIAG_CACHE"
job=$(FCC_URL=http://127.0.0.1:9999 "$worker" run -d . -n removed -a read example)
until_file "$FCC_WORKER_DIR/$job/exit"
grep -q 'lane=fcc reason=ok' "$FCC_WORKER_DIR/$job/attempts.log"
if grep -q '^model=wrong' "$FCC_WORKER_DIR/$job/meta"; then exit 1; fi
# The detached task must still read the launcher's cache after cd.
cd "$tmp"
printf '{"ts":%s,"healthy":["right/one"],"states":{"right/one":{"state":"ok"}}}\n' "$(date +%s)" > diag.json
printf '{"ts":%s,"healthy":[],"states":{}}\n' "$(date +%s)" > other/diag.json
job=$(FCC_WORKER_DIR=jobs FCC_DIAG_CACHE=diag.json "$worker" run -d other -n relative -a read example)
until_file "$FCC_WORKER_DIR/$job/exit"
grep -q 'lane=fcc reason=ok' "$FCC_WORKER_DIR/$job/attempts.log"
grep -qx 'model=right/one' "$FCC_WORKER_DIR/$job/meta"
# Provider pressure is scoped to the endpoint, but the root slot cap is shared.
touch hold
one=$("$worker" run -k lean -d . -n cap-one example)
until_file "$FCC_WORKER_DIR/$one/active"
mkdir -p "$HOME/.fcc/endpoints/$endpoint"
echo MODEL=right/two > "$HOME/.fcc/endpoints/$endpoint/.env"
printf '{"ts":%s,"endpoint":"%s","healthy":["right/two"],"states":{"right/two":{"state":"ok"}}}\n' "$(date +%s)" "$endpoint" > remote.json
two=$(FCC_URL=http://127.0.0.1:9999 FCC_DIAG_CACHE=remote.json "$worker" run -k lean -d . -n cap-two example)
until_file "$FCC_WORKER_DIR/$two/active"
grep -qx 'model=right/one' "$FCC_WORKER_DIR/$one/meta"
grep -qx 'model=right/two' "$FCC_WORKER_DIR/$two/meta"
printf '{"ts":%s,"healthy":["different/three"],"states":{"different/three":{"state":"ok"}}}\n' "$(date +%s)" > diag.json
third=$("$worker" run -k lean -d other -n cap-three example)
until_file "$FCC_WORKER_DIR/$third/queued"
[[ ! -e $FCC_WORKER_DIR/$third/active && -e $FCC_WORKER_DIR/$one/active && -e $FCC_WORKER_DIR/$two/active ]]
rm hold
for id in "$one" "$two" "$third"; do
  until_file "$FCC_WORKER_DIR/$id/exit"
  grep -qx 0 "$FCC_WORKER_DIR/$id/exit"
done
echo 'scheduler: ok'
