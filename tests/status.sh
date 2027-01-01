#!/usr/bin/env bash
# fcc-worker status: finished workers are worked out once, and a changed worker is worked out again.
set -euo pipefail
cd "$(dirname "$0")/.."

tmp=$(mktemp -d)
trap 'kill "${alive:-}" 2>/dev/null || true; rm -rf -- "$tmp"' EXIT
export FCC_HOME="$tmp/.fcc" FCC_WORKER_DIR="$tmp/.fcc/workers" FCC_SESSION_ID=test
export FCC_STATUS_TTL=0   # the records are changed by hand here
mkdir -p "$FCC_WORKER_DIR"
fail() { echo "FAIL: $1"; exit 1; }
status() { bin/fcc-worker status; }
worker() {  # NAME [EXIT] — the files a worker leaves behind
  local w="$FCC_WORKER_DIR/$1"
  mkdir -p "$w"; echo "model=lab/some-model" >"$w/meta"; printf 'do the\nthing %s' "$1" >"$w/prompt.txt"
  echo 999999999 >"$w/pid"; echo '{"is_error":false}' >"$w/out.json"
  [ -z "${2:-}" ] || echo "$2" >"$w/exit"
}

[ "$(status)" = "no workers" ] || fail "empty root"
worker a 0; worker b 124; worker c; worker d
sleep 60 & alive=$!
echo "$alive" >"$FCC_WORKER_DIR/d/pid"

first=$(status)
[[ $first == *"a "*"done "*"[some-model] do the thing a"* ]] || fail "finished worker: $first"
[[ $first == *"b "*"timeout "* && $first == *"c "*"lost "* && $first == *"d "*"running "* ]] || fail "states: $first"
[ "$(status)" = "$first" ] || fail "the second answer differs"
echo "ok: states"

printf '[swarm rules]\n- Do not commit.\n  Never.\n\nMend the menu\n' >"$FCC_WORKER_DIR/a/prompt.txt"
echo 'old line with [our own rules]' >"$FCC_WORKER_DIR/a/status-line"
[[ $(status) == *"[some-model] Mend the menu"* ]] || fail "the task is hidden behind the swarm rules"
printf 'do the\nthing a' >"$FCC_WORKER_DIR/a/prompt.txt"; rm "$FCC_WORKER_DIR/a/status-line"; first=$(status)
echo "ok: the task without the rules"

[ -s "$FCC_WORKER_DIR/a/status-line" ] || fail "a finished worker is not remembered"
[ ! -e "$FCC_WORKER_DIR/d/status-line" ] || fail "a running worker must not be remembered"
sed -i 's/thing/THING/' "$FCC_WORKER_DIR/a/status-line"
[[ $(status) == *"THING a"* ]] || fail "the remembered line is not used"
echo "ok: remembered"

# A lost worker that finishes after all, a retried one, and a line cut off while being written.
echo 130 >"$FCC_WORKER_DIR/c/exit"
echo "$alive" >"$FCC_WORKER_DIR/b/pid"; rm "$FCC_WORKER_DIR/b/exit"
printf 'half' >"$FCC_WORKER_DIR/a/status-line"
again=$(status)
[[ $again == *"c "*"stopped "* ]] || fail "new exit code ignored: $again"
[[ $again == *"b "*"running "* ]] || fail "restarted worker ignored: $again"
[[ $again == *"thing a"* && $again != *half* ]] || fail "half-written line used: $again"
echo "ok: changes"

# Held back by the memory gate (exit 75): not a failure, and it can be retried.
worker held 75
printf 'session=test\nwaiting_reason=low memory: 500 MiB free, needs 3072\n' >>"$FCC_WORKER_DIR/held/meta"
[[ $(FCC_LANG=en status) == *"held "*"no-memory (low memory: 500 MiB free, needs 3072; held back for lack of memory, can be retried)"* ]] ||
  fail "held back in status: $(status)"
rm -r "$FCC_WORKER_DIR"/{a,b,c,d}
hud=$(echo '{"session_id":"test"}' | FCC_LANG=en NO_COLOR=1 COLUMNS=160 bin/claude-fcc-hud)
[[ $hud == *"1 held back: low memory"* && $hud == *"held back: low memory, can be retried"* && $hud != *failed* ]] || fail "held back in the HUD: $hud"
echo "ok: held back for memory"

# The short list: what is open anywhere, and this window's own of today and yesterday. The rest is counted.
rm -rf "$FCC_WORKER_DIR"; mkdir -p "$FCC_WORKER_DIR/.server"; today=$(date +%m%d); old=$(date -d '5 days ago' +%m%d)
server() { printf 'script=/x/server-worker.sh\nname=%s\nsession=%s\nstate=%s\nsince=%s\nseen=%s\n' "$2" "$3" "$4" "$(date +%s)" "$(date +%s)" >"$FCC_WORKER_DIR/.server/$1"; }
server "$today-101010-mine-ab12" mine test done; server "$today-101011-theirs-ab13" theirs other failed
worker "$old-101015-api-dead beef-ab16"; echo "$alive" >"$FCC_WORKER_DIR/$old-101015-api-dead beef-ab16/pid"
server "$old-101012-mine-ab14" mine test done; server "$old-101013-open-ab15" open other queued
worker "$today-101014-CV editor-123" 0; echo session=test >>"$FCC_WORKER_DIR/$today-101014-CV editor-123/meta"
# Over, whatever their names and reasons say.
worker "$old-101016-api-dead running checks" 0; mkdir "$FCC_WORKER_DIR/$today-101018-two"; echo 0 >"$FCC_WORKER_DIR/$today-101018-two/exit"   # the beginning of the next name
worker "$today-101018-two words-ab18" 0; echo session=test >>"$FCC_WORKER_DIR/$today-101018-two words-ab18/meta"
server "$(date -d yesterday +%m%d)-101019-yesterday-ab19" yesterday test done
server "$old-101017-asks-ab17" 'does it work ❓' test done
short=$(FCC_LANG=en status 2>/dev/null)
[[ $short == *"-mine-ab12 "* && $short == *"-open-ab15 "* && $short == *"CV editor-123 "* && $short == *"two words-ab18 "* && $short == *"-yesterday-ab19 "* && $short == *"dead beef-ab16 "* ]] || fail "short list: $short"
[[ $short == "$(FCC_LANG=en FCC_STATUS_TTL=60 status 2>/dev/null)" ]] || fail "the kept answer is another one"
[[ $short != *ab13* && $short != *ab14* && $short != *"running checks"* && $short != *ab17* && $short == *"(+ 5 finished ones of other windows or older: fcc-worker status --all)"* ]] || fail "not short: $short"
all=$(bin/fcc-worker status --all); [[ $all == *ab13* && $all == *ab14* && $all != *"--all)"* ]] || fail "--all: $all"
none=$(env -u FCC_SESSION_ID -u CLAUDE_CODE_SESSION_ID -u CODEX_THREAD_ID bin/fcc-worker status); [[ $none == *ab13* && $none != *ab14* ]] || fail "without a window: $none"
echo "ok: the short list"
