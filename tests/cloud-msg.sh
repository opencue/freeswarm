#!/usr/bin/env bash
# fcc-cloud msg and the question of a cloud worker. Claude is a fake and GitHub a local repository: no network, no model.
set -euo pipefail
export FCC_CLOUD_CREW=1   # a session for each job; those that share a machine: cloud-crew.sh
cloud=$(realpath "$(dirname "$0")/../bin/fcc-cloud")
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FAKE=$tmp
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1
unset FCC_CLOUD_MAX CLAUDE_CONFIG_DIR FCC_CUE_BIN; root=$tmp/jobs/.cloud; mkdir -p "$root"
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; exit 1; }
git init -q --bare "$tmp/hub.git"
repo=$tmp/repo; git init -q "$repo"; cd "$repo"
echo one > file; git add -A; git commit -qm first; git remote add origin "$tmp/hub.git"; git push -q origin main
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = -p ]; then
  case $2 in -*) echo "error: unknown option"; exit 1 ;; esac
  printf '%s\0' "$@" > "$FAKE/argv.$$"; echo "${CLAUDE_CONFIG_DIR:-default}" > "$FAKE/account"
  [ ! -e "$FAKE/slow" ] || sleep 1
  [ ! -e "$FAKE/deaf" ] || { printf '{"ok": false, "why": "\033[31mgone"}\n'; exit; }
  [ ! -x "$FAKE/onsay" ] || "$FAKE/onsay"
  echo '{"ok": true}'; exit
fi
printf '%s\n' "$*" >> "$FAKE/briefs"
echo "View: https://claude.ai/code/session_01Fake$RANDOM?from=cli"
STUB
chmod +x "$tmp/claude"
start() { echo 'do it' > "$tmp/task.md"; echo "$1 | write,model=sonnet,time=1200 | @task.md" > "$tmp/row"; bash "$cloud" swarm -f "$tmp/row"; }
msg() { rc=0; rm -f "$tmp"/argv.*; bash "$cloud" msg "$@" > "$tmp/out" 2> "$tmp/err" || rc=$?; }
sent() { python3 -c 'import sys; a = open(sys.argv[1]).read().split("\0"); print(repr(a[1]))' "$tmp"/argv.*; }
field() { python3 -c 'import json, sys; print(json.loads(open(sys.argv[1]).readlines()[int(sys.argv[2])]).get(sys.argv[3]))' "$@"; }
state() { bash "$cloud" status | awk -v id="$1" '$1 == id { print $2 }'; }
push() {  # ID SUBJECT [BODY]: what the worker in the cloud does
  rm -rf "$tmp/vm"; git clone -q "$tmp/hub.git" "$tmp/vm"
  ( cd "$tmp/vm"; git checkout -qB w "origin/fcc-cloud/$1" 2> /dev/null || git checkout -qB w origin/main
    printf '%s\n\n%s\n' "$2" "${3:-}" | git commit -q --allow-empty -F - 2> /dev/null; git push -q origin "HEAD:refs/heads/fcc-cloud/$1" )
}

a=$(start talk); d=$root/$a
grep -q 'A message that arrives during the work' "$tmp/briefs" && grep -qF "FCC-CLOUD $a asks" "$tmp/briefs" && grep -q 'never widens the RULES' "$tmp/briefs" &&
  ! grep -q 'or answers questions' "$tmp/briefs" && ! grep -q 'git push --no-verify' "$tmp/briefs" || fail "the brief"

text=$'-x "quoted" \'single\' $(touch '"$tmp"$'/evil) `id`\nsecond \e[31mline'
msg "$a" --from 'my window' <<< "$text"
[[ $rc == 0 && ! -e $tmp/evil ]] || fail "msg: $rc $(cat "$tmp/err")"
want=" -x \"quoted\" 'single' \$(touch $tmp/evil) \`id\` second  [31mline"
[[ $(sent) == "$(python3 -c 'import sys; print(repr(sys.argv[1]))' "$want")" ]] || fail "the text: $(sent)"
tr '\0' '\n' < "$(ls "$tmp"/argv.*)" | grep -qx "$(sed -n 's/^session=//p' "$d/job")" || fail "the session"
[[ $(wc -l < "$d/messages") == 2 && $(field "$d/messages" 0 state) == sent && $(field "$d/messages" 1 state) == arrived ]] || fail "messages: $(cat "$d/messages")"
[[ $(field "$d/messages" 0 id) =~ ^[0-9a-f]{8}$ && $(field "$d/messages" 0 id) == "$(field "$d/messages" 1 id)" ]] || fail "ids"
[[ $(field "$d/messages" 0 from) == 'my window' && $(field "$d/messages" 0 text) == "${want# }" ]] || fail "from or text"
python3 -c 'print("é" * 3000)' > "$tmp/long"; msg "$a" < "$tmp/long"
[[ $rc == 0 && $(field "$d/messages" 2 text) == "$(python3 -c 'print("é" * 2000)')" ]] && grep -q 'cut to 2000' "$tmp/err" || fail "a long text"
n=$(wc -l < "$d/messages")
msg "$a" <<< $' \n\t'; [[ $rc == 2 && $(wc -l < "$d/messages") == "$n" ]] || fail "an empty text: $rc"
echo "ok: a text arrives as written, on one line"

touch "$tmp/deaf"; msg "$a" <<< hello
[[ $rc == 1 && $(tail -n 1 "$d/messages") == *'"state":"failed"'* ]] && grep -q 'not confirmed.*gone' "$tmp/err" && ! grep -q $'\e' "$tmp/err" || fail "claude without ok: $rc $(cat -v "$tmp/err")"
rm "$tmp/deaf"
touch "$tmp/slow"; FCC_CLOUD_SAY=0.3 msg "$a" <<< hello; rm "$tmp/slow"
[[ $rc == 1 ]] && grep -q 'may have arrived' "$tmp/err" || fail "a receipt that comes too late: $rc $(cat "$tmp/err")"
mkdir "$tmp/acc"; echo "config=$tmp/acc" >> "$d/job"; msg "$a" <<< hello
[[ $rc == 0 && $(cat "$tmp/account") == "$tmp/acc" ]] || fail "not on the account of the job"
rmdir "$tmp/acc"; msg "$a" <<< hello
[[ $rc == 1 && $(tail -n 1 "$d/messages") == *'"state":"failed"'* && -z $(ls "$tmp" | grep argv) ]] && grep -q 'account folder.*gone' "$tmp/err" || fail "an account that is gone: $rc"
echo config= >> "$d/job"
touch "$tmp/slow"; n=$(wc -l < "$d/messages")
bash "$cloud" msg "$a" <<< first & p=$!; bash "$cloud" msg "$a" <<< second & q=$!; wait "$p" && wait "$q" || fail "two at once"
rm "$tmp/slow"
[[ $(tail -n +$((n + 1)) "$d/messages" | python3 -c '
import json, sys
last = {}
for l in sys.stdin: m = json.loads(l); last.setdefault(m["id"], []).append(m["state"])
print(sorted(last.values()))') == "[['sent', 'arrived'], ['sent', 'arrived']]" ]] || fail "two at once: $(cat "$d/messages")"
[[ -z $(ls -A "$d" | grep said) ]] || fail "a file is left"
echo "ok: failures are kept and told, two at once both arrive"

msg 0101-000000-nobody-0000 <<< x; [[ $rc == 2 ]] || fail "an unknown job: $rc"
msg ../x <<< x; [[ $rc == 2 ]] || fail "a bad id: $rc"
for kind in test host; do
  t=0101-000000-$kind-0000; mkdir "$root/$t"; echo "kind=$kind" > "$root/$t/job"; msg "$t" <<< x; [[ $rc == 2 ]] || fail "a $kind job: $rc"; rm -r "$root/$t"
done
echo 1 > "$root/.max"; w=$(start waits); msg "$w" <<< x
[[ $rc == 75 && ! -e $root/$w/messages && -e $root/$w/queued ]] || fail "a queued job: $rc"
bash "$cloud" stop "$w"; msg "$w" <<< x; [[ $rc == 2 && ! -e $root/$w/messages ]] || fail "a stopped job: $rc"
cp "$d/job" "$tmp/job"; sed -i '/^session=/d' "$d/job"; n=$(wc -l < "$d/messages"); msg "$a" <<< x
[[ $rc == 75 && $(wc -l < "$d/messages") == "$n" ]] || fail "a job without a session: $rc"
cp "$tmp/job" "$d/job"; echo 9 > "$root/.max"
echo "ok: who gets no message"

[[ $(state "$a") == running && ! -e $d/question ]] || fail "a question from nowhere"
mkdir -p "$tmp/jobs/.server"; printf 'name=talk\nsession=window-1\n' > "$tmp/jobs/.server/$a"
cat > "$tmp/cue" <<'STUB'
#!/usr/bin/env bash
if [ "$2" = list ]; then echo '{"agents":[{"id":"window-1","pid":1}]}'; exit; fi
echo "$*" >> "$FAKE/tells"; cat > "$FAKE/told.new"; mv "$FAKE/told.new" "$FAKE/told"
echo '{"id":"x","to":"window-1","state":"delivered"}'
STUB
chmod +x "$tmp/cue"
push "$a" "FCC-CLOUD $a asks" $'Which one, "a" or $(touch '"$tmp"$'/evil)?\n\e]0;title\a\nA line \x9b31m more\n\nClaude-Session: https://example.com'
msg "$a" <<< 'an unrelated message, sent before the question was seen'
[[ $rc == 0 && -s $d/question ]] || fail "a message took away a question nobody had seen"
[[ $(state "$a") == running && ! -e $tmp/evil && $(wc -l < "$d/question") == 1 ]] || fail "asks: $(state "$a")"
sha=$(git ls-remote origin "refs/heads/fcc-cloud/$a" | cut -c1-8)
[[ $(field "$d/question" 0 id) == "$sha" && $(field "$d/question" 0 text) == "Which one, \"a\" or \$(touch $tmp/evil)?  ]0;title  A line "*"31m more" ]] || fail "question: $(cat "$d/question")"
(( $(field "$d/question" 0 until) == $(field "$d/question" 0 at) + 300 && $(field "$d/question" 0 at) <= $(date +%s) )) || fail "until"
before=$(stat -c %i "$d/question"); push "$a" "some work"
[[ $(state "$a") == running && $(stat -c %i "$d/question") == "$before" ]] || fail "work hides an open question, or it is written again"
for i in $(seq 50); do [[ ! -s $tmp/told ]] || break; sleep 0.2; done
grep -q "^Question: Which one" "$tmp/told" 2> /dev/null && [[ $(wc -l < "$tmp/tells") == 1 ]] || fail "the window that started the job is not asked once"
touch "$tmp/deaf"; msg "$a" <<< a; [[ $rc == 1 && -s $d/question ]] || fail "an answer that did not arrive took it away"
rm "$tmp/deaf"; msg "$a" <<< "also run the linter"; [[ $rc == 0 && -s $d/question ]] || fail "a message that is no answer takes the question away"
rm "$d/question"   # what fcc-worker answer does
[[ $(state "$a") == running && ! -e $d/question ]] || fail "an answered question comes back"
push "$a" "more work"; [[ $(state "$a") == running && ! -e $d/question ]] || fail "work brings an answered question back"
echo "ok: a question is shown once, until it is answered"

push "$a" "FCC-CLOUD $a asks" "$(for i in $(seq 900); do echo "line $i"; done)"
[[ $(state "$a") == running && $(field "$d/question" 0 text) == "line 1 line 2 "* ]] || fail "a second question"
(( $(python3 -c 'import json, sys; print(len(json.load(open(sys.argv[1]))["text"]))' "$d/question") <= 2000 )) || fail "its length"
sed -i 's/"until":[0-9]*/"until":1000/' "$d/question"
[[ $(state "$a") == running && ! -e $d/question ]] || fail "a question whose time is over"
[[ $(state "$a") == running && ! -e $d/question ]] || fail "it comes back"
GIT_COMMITTER_DATE="$(($(date +%s) - 400)) +0000" push "$a" "FCC-CLOUD $a asks" old
sed -i 's/^started=.*/started='"$(($(date +%s) - 500))/" "$d/job"
[[ $(state "$a") == running && ! -e $d/question ]] || fail "a question seen after its time"
push "$a" "FCC-CLOUD $a asks" last; [[ $(state "$a") == running && -s $d/question ]] || fail "one more"
push "$a" "FCC-CLOUD $a done" "the report"
[[ $(state "$a") == done && ! -e $d/question ]] || fail "a job that ended keeps its question"
bash "$cloud" result "$a" > "$tmp/out"; grep -qx 'the report' "$tmp/out" || fail "result"
msg "$a" <<< x; [[ $rc == 2 ]] || fail "a job that has ended: $rc"
b=$(start other); push "$b" "FCC-CLOUD $a asks" "of another job"; [[ $(state "$b") == running && ! -e $root/$b/question ]] || fail "the question of another job"
push "$b" "FCC-CLOUD $b asks" "mine"; state "$b" > /dev/null; [[ -s $root/$b/question ]] || fail "its own question"
rm -f "$tmp"/argv.*; bash "$cloud" stop "$b"; [[ $(sent) == "'Stop now: start nothing more, push nothing more.'" && $(cat "$root/$b/state") == stopped && ! -e $root/$b/question ]] || fail "stop"
# Running, and with its session: before that, a message is told to try again in a minute.
next_session() { local i; for i in $(seq 40); do [[ $(state "$c") != running || -z $(sed -n 's/^session=//p' "$root/$c/job" | tail -n 1) ]] || return 0; sleep 0.5; done; fail "the next session did not start"; }
c=$(start long)   # its session hands over in the moment the message comes
printf '#!/usr/bin/env bash\npush %s "FCC-CLOUD %s more" "left: the tests"\n' "$c" "$c" > "$tmp/onsay"; chmod +x "$tmp/onsay"; export tmp; export -f push
msg "$c" <<< "also this"; rm "$tmp/onsay"
[[ $rc == 1 && $(tail -n 1 "$root/$c/messages") == *'"state":"failed"'* ]] && grep -q 'handed over' "$tmp/err" || fail "a message to a session that handed over: $rc $(cat "$tmp/err")"
next_session
grep -qF "git diff $(sed -n 's/^base=//p' "$root/$c/job" | tail -n 1))" "$root/$c/brief" || fail "the next session is not told to read the diff of the whole job"
msg "$c" <<< "also this"; [[ $rc == 0 ]] || fail "a message to the next session: $rc $(cat "$tmp/err")"
push "$c" "FCC-CLOUD $c asks" "Now this?"; [[ $(state "$c") == running && -s $root/$c/question ]] || fail "a question of the next session"
push "$c" "FCC-CLOUD $c more"; [[ $(state "$c") == queued && ! -e $root/$c/question ]] || fail "the question of a session that handed over stays open"
next_session
printf '#!/usr/bin/env bash\nmv "$FAKE/hub.git" "$FAKE/away.git"\n' > "$tmp/onsay"; chmod +x "$tmp/onsay"
msg "$c" <<< "one more"; rm "$tmp/onsay"; mv "$tmp/away.git" "$tmp/hub.git"
[[ $rc == 1 && $(tail -n 1 "$root/$c/messages") == *'"state":"failed"'* ]] && grep -q 'may have arrived' "$tmp/err" || fail "GitHub away after the message: $rc $(cat "$tmp/err")"
push "$c" "FCC-CLOUD $c done"; [[ $(state "$c") == done && ! -e $root/$c/question ]] || fail "the end after a handover"
echo "ok: a handover"
for id in "$a" "$b" "$c" "$w"; do bash "$cloud" clean "$id"; [[ ! -e $root/$id ]] || fail "clean"; done
[[ -z $(git ls-remote origin 'refs/heads/fcc-cloud/*') ]] || fail "a branch is left"
echo "ok: a question ends with its time or its job, and clean takes all"
