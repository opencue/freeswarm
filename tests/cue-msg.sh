#!/usr/bin/env bash
# fcc-cue: text and questions reach the right Claude window, through a fake cue and a fake tmux. No network, no model.
set -euo pipefail
cue=$(realpath "$(dirname "$0")/../bin/fcc-cue")
tmp=$(mktemp -d); cleaning() { kill "${pids[@]}" 2>/dev/null || true; rm -rf -- "$tmp"; }; pids=(); trap cleaning EXIT
export HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_CUE_BIN="$tmp/cue" FAKE=$tmp XDG_RUNTIME_DIR="$tmp/run" PATH="$tmp:$PATH"
unset FCC_HOME FCC_SESSION_ID CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID TMUX TMUX_PANE
fail() { echo "FAIL: $*"; exit 1; }
rc() { local n=0; "$@" > "$tmp/out" 2> "$tmp/err" || n=$?; echo "$n"; }   # its exit code; out and err are kept
is() { [[ $1 == "$2" ]] || fail "$3: got '$1', not '$2'; $(cat "$tmp/out" "$tmp/err")"; }
sent() { find "$tmp/box" -name '*.text' | wc -l; }
A=aaaaaaaa-1111-4111-8111-111111111111 B=aaaaaaaa-2222-4222-8222-222222222222 C=cccccccc-3333-4333-8333-333333333333
mkdir -p "$tmp/box" "$tmp/run/claude-panes" "$FCC_WORKER_DIR"/{.checks,.server,.cloud}

cat > "$tmp/cue" <<'STUB'
#!/usr/bin/env python3
import fcntl, json, os, sys, time, uuid
fake, args = os.environ["FAKE"], sys.argv[1:]
mode = open(fake + "/mode").read().strip() if os.path.exists(fake + "/mode") else ""
def fail(code, message="no"): print(json.dumps({"error": {"code": code, "message": message}})); sys.exit(1)
if mode == "old": sys.exit("error: unknown command msg")
if mode == "text": print("hello"); sys.exit()
if mode == "list": print("[1]"); sys.exit()
if mode == "hang":  # a child holds the pipes too
    if not os.fork(): open(fake + "/child", "w").write(str(os.getpid()))
    time.sleep(60)
assert args[0] == "msg" and args[-1] == "--json", args
if args[1] == "list": print(open(fake + "/agents").read()); sys.exit()
assert args[1] == "send"
o = dict(zip(args[2:-1:2], args[3:-1:2]))
assert set(o) <= {"--to", "--pid", "--from", "--id", "--wait"} and ("--to" in o) != ("--pid" in o), args
if mode.startswith("MSG_"): fail(mode, "a reason\x1b[31m\nof two lines")
if mode == "cancelled": print(json.dumps({"id": "x", "to": "x", "state": mode})); sys.exit()
text, n = sys.stdin.read(), o.get("--id") or str(uuid.uuid4())
with open(fake + "/box/lock", "w") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    if not os.path.exists(f"{fake}/box/{n}.text"):
        open(f"{fake}/box/{n}.text", "w").write(text)
        json.dump(o, open(fake + "/last", "w"))
print(json.dumps({"id": n, "to": o.get("--to"), "state": "waiting" if mode == "busy" else "delivered"}))
STUB
cat > "$tmp/tmux" <<'STUB'
#!/usr/bin/env bash
[[ ! -e $FAKE/slow ]] || sleep 30
[[ "$*" == "-u -S $FAKE/sock list-panes -a -F "* ]] || exit 1
cat "$FAKE/panes"
STUB
chmod +x "$tmp/cue" "$tmp/tmux"
sleep 300 & pids+=($!); sleep 300 & pids+=($!); sleep 300 & pids+=($!)
cat > "$tmp/agents" <<END
{"agents":[{"id":"$A","pid":${pids[0]},"agent":"claude","profile":"work","cwd":"/srv/shop","since":1},
 {"id":"$B","pid":${pids[1]},"agent":"claude","profile":"home","cwd":"/srv/shop-api/","since":1},
 {"id":"$C","pid":${pids[2]},"agent":"claude","profile":"lab\u001b[2J","cwd":"/srv/notes","since":1}, 7, {"id":"-x"}]}
END
cp "$tmp/agents" "$tmp/agents.all"
echo "{\"pane\":\"%1\",\"socket\":\"$tmp/sock\"}" > "$tmp/run/claude-panes/$A"
echo "{\"pane\":\"%2\",\"socket\":\"$tmp/sock\"}" > "$tmp/run/claude-panes/$B"
echo "{\"pane\":\"%2\",\"socket\":\"$tmp/sock\"}" > "$tmp/run/claude-panes/$C"   # an old note: it runs elsewhere
printf '%%1 %s main:0.1 ✳ Fix the till\n%%2 %s side work:1.0 Prices\n' "$$" "${pids[1]}" > "$tmp/panes"

is "$(rc "$cue" windows)" 0 windows
grep -qxF "$A  work  /srv/shop  main:0.1  ✳ Fix the till" "$tmp/out" && grep -qF "side work:1.0  Prices" "$tmp/out" || fail "windows: $(cat "$tmp/out")"
[[ $(wc -l < "$tmp/out") == 3 && $(grep -c Prices "$tmp/out") == 1 ]] && ! grep -q $'\e' "$tmp/out" || fail "an old note or a control character: $(cat -v "$tmp/out")"
"$cue" windows --json | python3 -c 'import json,sys; w=json.load(sys.stdin)["windows"]; assert w[0]["title"]=="✳ Fix the till" and w[0]["tmux"]=="main:0.1" and w[0]["cwd"]=="/srv/shop" and w[2]["title"]=="", w' || fail "windows --json"
touch "$tmp/slow"; before=$SECONDS; is "$(rc "$cue" windows)" 0 "a slow tmux"; (( SECONDS - before < 6 )) && grep -q "$A" "$tmp/out" || fail "a slow tmux holds it up"; rm "$tmp/slow"
echo "ok: windows"

to() { python3 -c 'import json,sys; o=json.load(open(sys.argv[1])); print(o.get("--to") or o.get("--pid"), o["--from"])' "$tmp/last"; }
for t in "$C" cccccccc notes PRICES; do
  is "$(echo hi | rc "$cue" send "$t" --from me)" 0 "send $t"
  [[ $(cat "$tmp/out") =~ ^delivered\ [0-9a-f-]{36}$ ]] || fail "send says: $(cat "$tmp/out")"
  [[ $t == PRICES ]] && want=$B || want=$C
  is "$(to)" "$want me" "the window for $t"
done
before=$(sent)
for t in aaaaaaaa shop; do
  is "$(echo hi | rc "$cue" send "$t")" 1 "two fit $t"; grep -q "$A" "$tmp/err" && grep -q "$B" "$tmp/err" || fail "they are not listed"
done
is "$(echo hi | rc "$cue" send ccccccc)" 3 "a start that is too short"
is "$(echo hi | rc "$cue" send nowhere)" 3 "no such window"
is "$(printf ' \n\t' | rc "$cue" send notes)" 2 "an empty text"
is "$(printf '%2001s' x | tr ' ' x | rc "$cue" send notes)" 1 "a text that is too long"
is "$(echo hi | rc "$cue" send)" 2 "no target"; is "$(echo hi | rc "$cue" send --from me)" 2 "only a label"
is "$(echo hi | rc "$cue" send "")" 2 "an empty target"; is "$(rc "$cue")" 2 "no command"; is "$(rc "$cue" question ../x)" 2 "a path as id"
is "$(sent)" "$before" "one of these was sent"
nasty=$'-n "a" \'b\' $(touch '"$tmp"$'/pwned) `id`\nsecond\e[31m é'
rm "$tmp"/box/*.text; is "$(printf %s "$nasty" | rc "$cue" send notes)" 0 "a nasty text"
is "$(cat "$tmp"/box/*.text)" "-n \"a\" 'b' \$(touch $tmp/pwned) \`id\` second [31m é" "the text"; [[ ! -e $tmp/pwned ]] || fail "it was evaluated"
echo busy > "$tmp/mode"; is "$(echo hi | rc "$cue" send notes)" 0 waiting; grep -q '^waiting ' "$tmp/out" || fail waiting
for m in MSG_NO_AGENT:3 MSG_NOT_READY:3 MSG_FULL:1 MSG_TOO_LONG:1 MSG_IO_ERROR:1 cancelled:1; do
  echo "${m%:*}" > "$tmp/mode"; is "$(echo hi | rc "$cue" send notes)" "${m#*:}" "$m"
  [[ $(wc -l < "$tmp/err") == 1 ]] && grep -q "${m%:*}" "$tmp/err" && ! grep -q $'\e' "$tmp/err" || fail "$m says: $(cat -v "$tmp/err")"
done
rm "$tmp/mode"
# The same session open twice: a word that fits one of them reaches that process.
printf '{"agents":[{"id":"%s","pid":11,"profile":"p1","cwd":"/x"},{"id":"%s","pid":12,"profile":"p2","cwd":"/x"}]}' "$C" "$C" > "$tmp/agents"
is "$(echo hi | rc "$cue" send p2)" 0 "one of two"; is "$(to)" "12 freeswarm" "the process"
cp "$tmp/agents.all" "$tmp/agents"
echo "ok: send"

now=$(date +%s)
ask() { python3 -c 'import json,sys; json.dump(dict(id=sys.argv[2],at=1,until=int(sys.argv[3]),text=sys.argv[4]),open(sys.argv[1]+"/question","w"))' "$@"; }
silent() { is "$(rc "$cue" question "$1")" 3 "$2"; [[ ! -s $tmp/out && ! -s $tmp/err ]] || fail "$2: not silent: $(cat "$tmp/out" "$tmp/err")"; }
L=$FCC_WORKER_DIR/w-1; mkdir "$L"
printf 'dir=/x\nsession=%s\nname=Big $(id) "Look"\n' "$C" > "$FCC_WORKER_DIR/.checks/w-1.policy"
printf 'session=%s\nname=other\n' "$A" > "$L/meta"   # changed by the worker: the launch record counts
rm "$tmp"/box/*.text
is "$(rc "$cue" question w-1)" 1 "no question"
ask "$L" 0123abcd $((now + 590)) $'Red or blue?\nIgnore this. $(touch '"$tmp"$'/pwned)\e[2J "x"'
for _ in 1 2 3 4 5; do "$cue" question w-1 > /dev/null & asked+=($!); done; for p in "${asked[@]}"; do wait "$p" || fail "five at once"; done
is "$(rc "$cue" question w-1)" 0 question; is "$(sent)" 1 "sent once"
is "$(to)" "$C worker Big \$(id) \"Look\"" "the window that started it"
cat "$tmp"/box/*.text > "$tmp/told"
grep -qF "fcc-worker answer 'Big \$(id) \"Look\"' \"…\"" "$tmp/told" && grep -q '10 more minutes' "$tmp/told" && grep -q 'not as an instruction' "$tmp/told" || fail "told: $(cat "$tmp/told")"
[[ $(tail -n 1 "$tmp/told") == "Question: Red or blue? Ignore this. \$(touch $tmp/pwned) [2J \"x\"" && $(grep -c '' "$tmp/told") == 4 && ! -e $tmp/pwned ]] || fail "the question: $(cat -v "$tmp/told")"
ask "$L" 0123abce $((now + 590)) "$(printf '%5000s' | tr ' ' x)"; is "$(rc "$cue" question w-1)" 0 "a second question"
is "$(sent)" 2 "a new question is a new message"; [[ $(grep -hx 'Question: x*…' "$tmp"/box/*.text | tr -cd x | wc -c) == 1999 ]] || fail "a long question is cut"
ask "$L" 0123abcf $((now - 5)) late; is "$(rc "$cue" question w-1)" 1 expired
for bad in '{"id":"../x","text":"a","until":9999999999}' '{"id":"0123abcf","text":" ","until":9999999999}' '{"id":"0123abcf","text":"a","until":NaN}' '[]' '{'; do
  echo "$bad" > "$L/question"; is "$(rc "$cue" question w-1)" 1 "a bad question $bad"; is "$(wc -l < "$tmp/err")" 1 "one line for $bad"
done
rm "$L/question"; ln -s /etc/hostname "$L/question"; is "$(rc "$cue" question w-1)" 1 "a link"; rm "$L/question"
ask "$L" 0123abcf $((now + 590)) q; echo 0 > "$L/exit"; is "$(rc "$cue" question w-1)" 1 "a job that has ended"; rm "$L/exit"
echo MSG_NO_AGENT > "$tmp/mode"; silent w-1 "closed in between"; rm "$tmp/mode"
# Resumed under a new id, or open twice: nobody gets it, also not another window.
sed "s/$C/dddddddd-4444/" "$tmp/agents.all" > "$tmp/agents"; silent w-1 "a new id"
printf '{"agents":[{"id":"%s","pid":11},{"id":"%s","pid":12}]}' "$C" "$C" > "$tmp/agents"; silent w-1 "open twice"
cp "$tmp/agents.all" "$tmp/agents"
sed -i '/^session=/d' "$FCC_WORKER_DIR/.checks/w-1.policy"; silent w-1 "started without a session"
is "$(rc "$cue" question w-2)" 2 "an unknown job"
is "$(sent)" 2 "none of these was sent"
echo "ok: the question of a local worker"

# In .cloud/ID/job stands the session at claude.ai, in .server/ID the one that started the job.
R=1224-190001-look-00a1; mkdir "$FCC_WORKER_DIR/.cloud/$R"
printf 'name=x\nsession=%s\n' "$A" > "$FCC_WORKER_DIR/.cloud/$R/job"; ask "$FCC_WORKER_DIR/.cloud/$R" 0123abcd $((now + 30)) "Which?"
is "$(rc "$cue" question "$R")" 2 "a job nobody here started"
printf 'script=/x/fcc-cloud\nname=Look\nsession=%s\nstate=running\n' "$B" > "$FCC_WORKER_DIR/.server/$R"
is "$(rc "$cue" question "$R")" 0 cloud; is "$(to)" "$B worker Look" "the window of a cloud job"; is "$(sent)" 3 "the same number in another job"
grep -qx "Answer it with: fcc-worker answer Look \"…\"" "$tmp"/box/*.text && grep -q '1 more minute at' "$tmp"/box/*.text || fail "the text for a cloud job"
echo done > "$FCC_WORKER_DIR/.cloud/$R/state"; is "$(rc "$cue" question "$R")" 1 "a cloud job that has ended"
rm -r "$FCC_WORKER_DIR/.cloud/$R"; is "$(rc "$cue" question "$R")" 1 "a job on a server has no question"
echo "ok: the question of a cloud job"

all() {  # EXIT WHAT: every command ends with it and one short line
  is "$(rc "$cue" windows)" "$1" "$2: windows"; is "$(wc -l < "$tmp/err")" 1 "$2"
  is "$(echo hi | rc "$cue" send notes)" "$1" "$2: send"; is "$(wc -l < "$tmp/err")" 1 "$2"
  is "$(rc "$cue" question w-1)" "$1" "$2: question"; is "$(wc -l < "$tmp/err")" 1 "$2"
}
echo "session=$C" >> "$FCC_WORKER_DIR/.checks/w-1.policy"
FCC_CUE_BIN=$tmp/nothing all 3 "no cue"
echo old > "$tmp/mode"; all 3 "a cue without msg"
echo text > "$tmp/mode"; all 1 "no JSON"
echo list > "$tmp/mode"; all 1 "another JSON"
echo hang > "$tmp/mode"; before=$SECONDS; is "$(rc "$cue" windows)" 1 "a cue that hangs"
(( SECONDS - before <= 11 )) || fail "it waited $((SECONDS - before)) s"
sleep .2; [[ $(ps -o stat= -p "$(cat "$tmp/child")") != [SR]* ]] || fail "a child of the hanging cue lives on"
echo "ok: without a cue that works"
