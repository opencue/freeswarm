#!/usr/bin/env bash
# fcc-day and fcc-overview: made-up records in a temporary FCC_HOME, haszno and ego-browser are fakes. No network, no model.
set -euo pipefail
here=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d); sleeper=
trap 'kill $sleeper 2>/dev/null || true; rm -rf -- "$tmp"' EXIT
export PATH="$tmp/fake:$(getconf PATH)" HOME=$tmp FCC_HOME="$tmp/.fcc" FCC_LANG=en FAKE=$tmp TMPDIR=$tmp
unset FCC_WORKER_DIR FCC_GALLERY_DIR FCC_ASKS FCC_OVERVIEW FCC_SESSION_ID CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID
w=$FCC_HOME/workers
fail() { echo "FAIL: $*"; cat "$tmp/out" "$tmp/err" 2>/dev/null || true; exit 1; }
mkdir -p "$tmp/fake" "$w/.server" "$w/.cloud"
cat > "$tmp/fake/haszno" <<'SH'
#!/bin/sh
echo "$*" >> "$FAKE/haszno.log"
[ ! -e "$FAKE/haszno.fail" ] || { echo 'no login' >&2; exit 1; }
if [ "$2" = get ]; then [ -e "$FAKE/sent.json" ] && echo '{"revision":3}' || exit 1
else for last in "$@"; do case $last in @*) cp "${last#@}" "$FAKE/sent.json";; esac; done; echo '{"url":"https://haszno.com/app/sajat-oldalak?ownPage=x"}'; fi
SH
printf '#!/bin/sh\ncat > "$FAKE/ego.js"\n' > "$tmp/fake/ego-browser"
chmod +x "$tmp"/fake/*

now=$(date +%s)
sleep 300 & sleeper=$!
job() {  # ID EXIT(- = none) META-LINES...
  local d=$w/$1 code=$2; shift 2; mkdir -p "$d"
  printf '%s\n' "name=${d##*-}" "dir=/src/shop" "started=$((now - 600))" "session=secret-session" "account=codex:anna" "$@" > "$d/meta"
  [[ $code == - ]] || echo "$code" > "$d/exit"
}
job 0101-000001-done 0
printf '{"type":"result","is_error":false,"result":"ok","usage":{"input_tokens":100,"output_tokens":20,"cache_read_input_tokens":3,"cache_creation_input_tokens":0}}\n' > "$w/0101-000001-done/out.json"
job 0101-000002-slow 124
job 0101-000003-check 3 check_result=fail
job 0101-000004-stop 130
job 0101-000005-gone -; echo 999999999 > "$w/0101-000005-gone/pid"; touch -d '-2 minutes' "$w/0101-000005-gone/meta"
job 0101-000006-run - "name=<script>alert(1)</script>‮ sk-ant-api03-abcdefghij0123456789"; echo $sleeper > "$w/0101-000006-run/pid"; touch "$w/0101-000006-run/start.mark"
printf '{"id":"q1","at":%d,"until":%d,"text":"Red or <i>blue</i>? ask anna@example.com, codex:anna"}' "$now" "$((now + 300))" > "$w/0101-000006-run/question"
job 0101-000007-late -; echo $sleeper > "$w/0101-000007-late/pid"
printf '{"id":"q2","at":%d,"until":%d,"text":"EXPIRED QUESTION"}' "$((now - 900))" "$((now - 600))" > "$w/0101-000007-late/question"
job 0101-000008-old 0; touch -d '-3 days' "$w/0101-000008-old/exit"
cloud() {  # ID SERVER-STATE
  mkdir -p "$w/.cloud/$1"
  printf 'script=/x/bin/fcc-cloud\ndir=/src/site\nname=%s\nsession=s\nstate=%s\nsince=%s\n' "${1##*-}" "$2" "$now" > "$w/.server/$1"
}
cloud 0101-000009-cdone done
printf 'store=/src/site/.git\nstarted=%s\nstarted=%s\n' "$((now - 900))" "$((now - 300))" > "$w/.cloud/0101-000009-cdone/job"
printf 'USAGE messages=2 output=5 input=10 cache_write=1 cache_read=4\n' > "$w/.cloud/0101-000009-cdone/usage"
cloud 0101-000010-cfail running   # the launcher knows more than the last answer
echo failed > "$w/.cloud/0101-000010-cfail/state"; echo 'reason=no GitHub access' > "$w/.cloud/0101-000010-cfail/job"

"$here/fcc-day" --json > "$tmp/out" 2> "$tmp/err" || fail "day"
python3 - "$tmp/out" <<'PY' || fail "what the day says"
import json, sys
d = json.load(open(sys.argv[1]))
assert d["counts"] == {"done": 2, "failed": 3, "lost": 1, "stopped": 1, "running": 2, "queued": 0}, d["counts"]
assert d["tokens"] == {"total": 143, "output": 25, "known_jobs": 2, "ended_jobs": 7} and d["quota"] is None, d["tokens"]
assert d["projects"]["shop"]["done"] == 1 and d["projects"]["site"]["failed"] == 1, d["projects"]
reasons = {f["name"]: f["reason"] for f in d["failures"]}
assert reasons["slow"] == "its time ran out" and reasons["check"] == "the check did not pass" and reasons["cfail"] == "no GitHub access", reasons
assert d["waits"][0]["seconds"] >= 600 and any(x["name"] == "cdone" and x["seconds"] == 600 for x in d["waits"]), d["waits"]
PY
"$here/fcc-day" --date 2000-01-01 > "$tmp/out" 2> "$tmp/err" || fail "an empty day"
grep -q 'done 0 ' "$tmp/out" && grep -q 'Tokens: unknown' "$tmp/out" || fail "an empty day says nothing is known"
! "$here/fcc-day" --date nonsense > "$tmp/out" 2> "$tmp/err" || fail "a wrong date is no success"
FCC_LANG=hu "$here/fcc-day" > "$tmp/out" 2>&1 && grep -q 'Legfontosabb hibák' "$tmp/out" || fail "Hungarian"
! grep -qE 'abcdefghij0123456789|anna|‮' "$tmp/out" || fail "a secret or an account name in the text"

"$here/fcc-overview" --refresh > "$tmp/out" 2> "$tmp/err" || fail "refresh before the first page"
[[ ! -e $tmp/haszno.log ]] || fail "uploaded though the owner never made the page"
"$here/fcc-overview" > "$tmp/out" 2> "$tmp/err" || fail "no page"
grep -qx 'https://haszno.com/app/sajat-oldalak?ownPage=x' "$tmp/out" || fail "no link"
[[ ! -e $tmp/ego.js ]] || fail "shown without --open"
python3 - "$tmp/sent.json" <<'PY' || fail "what the page says"
import json, sys
d = json.load(open(sys.argv[1])); h = d["html"]
assert d["replies"] is False, "the page must take no notes"
for word in ("Red or &lt;i&gt;blue&lt;/i&gt;?", "fcc-worker answer 0101-000006-run", "&lt;script&gt;", "width=device-width", "Waiting for you (1)", "Running now (2)", "Ready today (2)"):
    assert word in h, word
for word in ("<script", "<i>blue", "abcdefghij0123456789", "anna", "EXPIRED QUESTION", "secret-session", "\u202e", "src="):
    assert word not in h, word
assert h.index("Waiting for you") < h.index("Running now") < h.index("Ready today") < h.index("Today in short")
PY
first=$(grep -o 'raj-[0-9a-f]*' "$tmp/haszno.log" | head -n 1)
"$here/fcc-overview" --open > "$tmp/out" 2> "$tmp/err" || fail "again"
[[ $(grep -o 'raj-[0-9a-f]*' "$tmp/haszno.log" | sort -u) == "$first" ]] || fail "another address"
python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["revision"] == 3' "$tmp/sent.json" || fail "not a new version"
grep -q 'ownPage=x' "$tmp/ego.js" || fail "--open does not show it"

puts() { grep -c ' put ' "$tmp/haszno.log" || true; }
before=$(puts)
FCC_OVERVIEW=0 "$here/fcc-overview" --refresh || fail "off"
[[ $(puts) == "$before" ]] || fail "FCC_OVERVIEW=0 still uploads"
# Many events at once: they wait for the pause, then one upload has them all.
start=$(date +%s%N)
for _ in 1 2 3 4 5; do FCC_OVERVIEW_PAUSE=2 "$here/fcc-overview" --refresh 2>> "$tmp/err" & refreshes+=($!); done
for p in "${refreshes[@]}"; do wait "$p" || fail "a refresh failed"; done
[[ $(( $(puts) - before )) -ge 1 && $(( $(puts) - before )) -le 2 ]] || fail "$(( $(puts) - before )) uploads for five events"
(( $(date +%s%N) - start > 500000000 )) || fail "did not wait for its turn"
# By hand it goes at once, also while a refresh waits for its turn.
FCC_OVERVIEW_PAUSE=30 "$here/fcc-overview" --refresh & waiter=$!
sleep 0.5
start=$(date +%s); timeout 10 "$here/fcc-overview" > "$tmp/out" 2> "$tmp/err" || fail "by hand behind a waiting refresh"
(( $(date +%s) - start < 10 )) || fail "by hand waited"
kill $waiter; wait $waiter 2>/dev/null || true
touch "$tmp/haszno.fail"
! "$here/fcc-overview" > "$tmp/out" 2> "$tmp/err" || fail "a refused page is no success"
grep -q 'no login' "$tmp/err" || fail "why it was refused"
! FCC_OVERVIEW_PAUSE=0 "$here/fcc-overview" --refresh > "$tmp/out" 2> "$tmp/err" || fail "a refused refresh is no success"
rm "$tmp/haszno.fail"

# 1700 records are read in under a second.
python3 - "$w" <<'PY'
import os, sys
for n in range(1700):
    d = f"{sys.argv[1]}/0101-100000-bulk{n}"; os.mkdir(d)
    open(d + "/meta", "w").write(f"name=bulk{n}\ndir=/src/shop\nstarted=1\nkind=task\n")
    open(d + "/exit", "w").write("1\n" if n % 5 == 0 else "0\n")
PY
start=$(date +%s%N)
"$here/fcc-day" > "$tmp/out" 2> "$tmp/err" || fail "many records"
ms=$(( ($(date +%s%N) - start) / 1000000 ))
(( ms < 1000 )) || fail "$ms ms for 1700 records"
"$here/fcc-overview" -o "$tmp/page.html" 2> "$tmp/err" || fail "-o"
(( $(stat -c %s "$tmp/page.html") < 100000 )) || fail "the page grows with the records"
echo "PASS overview (1700 records: $ms ms)"
