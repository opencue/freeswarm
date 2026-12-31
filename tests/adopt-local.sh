#!/usr/bin/env bash
# fcc-worker adopt for workers that run on this computer: who may take them, where the new owner is noted, and that the launch record
# stays as it was. Claude is a stub: no network, no model.
set -euo pipefail
bin=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d); pids=()
trap 'touch "$tmp/go"; kill "${pids[@]}" 2>/dev/null || true; for f in "$tmp"/jobs/*/pid; do [[ -f ${f%pid}exit ]] || kill "$(cat "$f" 2>/dev/null)" 2>/dev/null || true; done; rm -rf -- "$tmp" 2>/dev/null || { sleep 1; rm -rf -- "$tmp"; }' EXIT
export HOME=$tmp FCC_HOME="$tmp/.fcc" FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR=$bin FCC_CLAUDE_BIN="$tmp/bin/claude" FAKE=$tmp PATH="$tmp/bin:$(getconf PATH)"
export FCC_LANG=en FCC_GALLERY=off FCC_SERVER_POLL=9999 FCC_MIN_FREE_MB=0 FCC_LOAD_WAIT_MAX=1 FCC_MSG_WAIT=15 GIT_CONFIG_GLOBAL="$tmp/gitconfig" NO_COLOR=1 COLUMNS=160 LC_ALL=C.UTF-8
unset FCC_SESSION_ID CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID CLAUDE_CONFIG_DIR FCC_URL TMUX TMUX_PANE FCC_HUD_ALL FCC_HUD_WAVE FCC_HUD_ROWS FCC_HUD_STEPS FCC_HUD_FORCE_ALIVE FCC_LAUNCHER
printf '[user]\n name = t\n email = t@t\n' > "$tmp/gitconfig"
jobs=$tmp/jobs checks=$tmp/jobs/.checks beats=$tmp/jobs/.windows; mkdir -p "$tmp/bin" "$checks" "$beats"
fail() { echo "FAIL: $*; exit ${rc:-}: $(cat "$tmp/out" 2>/dev/null)"; exit 1; }
as() { local me=$1; shift; rc=0; FCC_SESSION_ID=$me "$bin/fcc-worker" "$@" > "$tmp/out" 2>&1 || rc=$?; }   # WINDOW COMMAND…
says() { grep -qF -- "$1" "$tmp/out"; }
hud() { printf '{"session_id":"%s"%s}' "$1" "${2:+,\"cwd\":\"$2\"}" | "$bin/claude-fcc-hud"; }   # WINDOW [FOLDER]; without one no heartbeat
beat() { touch -d "$2 seconds ago" "$beats/$(printf %s "$1" | sha256sum | cut -c1-32)"; }   # WINDOW AGE
mark() { sed -n 's/^owner=//p' "$checks/$1.owner" 2>/dev/null || true; }
until_() { local n; for n in {1..100}; do ! "$@" || return 0; sleep .1; done; fail "waited in vain: $*"; }
stub() {  # ID NAME SESSION [DIR]: the record of a worker that runs
  mkdir -p "$jobs/$1"; sleep 300 & pids+=($!); echo $! > "$jobs/$1/pid"; echo task > "$jobs/$1/prompt.txt"
  printf 'dir=%s\nallow=Read\nstarted=%s\nsession=%s\nname=%s\nkind=lean\n' "${4:-$tmp/repo}" "$(date +%s)" "$3" "$2" | tee "$jobs/$1/meta" > "$checks/$1.policy"
}
ln -s /bin/true "$tmp/bin/systemctl"; ln -s /bin/false "$tmp/bin/systemd-run"; ln -s /bin/true "$tmp/bin/fcc-diag"
cat > "$tmp/bin/claude" <<'STUB'
#!/usr/bin/env python3
# Works until the file go is there, and answers a message at once.
import json, os, sys, threading, time
sys.stdin.readline()
def heard():
    for line in sys.stdin: open(os.environ["FAKE"] + "/heard", "a").write(json.loads(line)["message"]["content"] + "\n")
threading.Thread(target=heard, daemon=True).start()
print(json.dumps({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "t", "name": "Read", "input": {}}]}}), flush=True)
while not os.path.exists(os.environ["FAKE"] + "/go"): time.sleep(.1)
print(json.dumps({"type": "result", "is_error": False, "result": "the answer", "num_turns": 1}, separators=(",", ":")), flush=True)
os._exit(0)
STUB
chmod +x "$tmp/bin/claude"
for r in repo else; do git init -q "$tmp/$r"; git -C "$tmp/$r" commit -q --allow-empty -m first; done
git -C "$tmp/repo" worktree add -q "$tmp/tree"; cd "$tmp/repo"
beat closed 601; beat open 5

# A real worker with a stub model: taken over while it runs, followed to its end from the new window, and started again there.
as closed run -n steer -d "$tmp/repo" -m claude "the task"; [[ $rc == 0 ]] || fail run
W=$(cat "$tmp/out"); until_ test -s "$jobs/$W/out.json"
[[ $(hud closed) == *steer* && $(hud me "$tmp/repo") == *'1 job whose window closed · fcc-worker adopt --here'* ]] || fail "before: $(hud me "$tmp/repo")"
cp "$checks/$W.policy" "$tmp/policy"; pid=$(cat "$jobs/$W/pid")
as me adopt steer; [[ $rc == 0 && $(mark $W) == me ]] && says "taken → $W (steer)" || fail "a worker of a closed window"
cmp -s "$tmp/policy" "$checks/$W.policy" && grep -qx session=closed "$jobs/$W/meta" && ! grep -q '^owner=' "$jobs/$W/meta" || fail "the launch record changed"
[[ $(stat -c %a "$checks/$W.owner") == 600 && $(cat "$jobs/$W/pid") == "$pid" ]] && kill -0 "$pid" || fail "the worker itself was touched"
[[ $(hud me "$tmp/repo") == *steer* && $(hud me "$tmp/repo") != *'whose window'* && -z $(hud closed) ]] || fail "the HUDs: me $(hud me), closed $(hud closed)"
as me adopt steer; [[ $rc == 0 ]] && says "already of this window" || fail "mine already"
as me msg steer "also this"; [[ $rc == 0 ]] && grep -qx "also this" "$tmp/heard" || fail "msg by name"
as closed msg steer no; [[ $rc == 2 ]] && says "another session" || fail "msg from the old window"
printf '{"id":"0badcafe","at":%s,"text":"Red or blue?","until":%s}' "$(date +%s)" "$(($(date +%s) + 600))" > "$jobs/$W/question"
as me questions; says "Red or blue?" || fail "questions in the new window"
as closed questions; says "no open questions" || fail "questions in the old window"
new=aaaaaaaa-1111-4111-8111-111111111111; printf 'owner=%s\n' $new > "$checks/$W.owner"
printf '#!/usr/bin/env bash\nif [[ $2 == list ]]; then echo '"'"'{"agents":[{"id":"%s","pid":%s,"agent":"claude","profile":"p","cwd":"/","since":1}]}'"'"'\nelse echo "$*" > "%s/sent"; echo '"'"'{"id":"x","to":"%s","state":"delivered"}'"'"'; fi\n' $new $$ "$tmp" $new > "$tmp/cue"; chmod +x "$tmp/cue"
FCC_CUE_BIN=$tmp/cue bash "$bin/fcc-cue" question $W > "$tmp/out" 2>&1 && grep -qF -- "--to $new" "$tmp/sent" || fail "the question did not go to the new window"
echo owner=me > "$checks/$W.owner"; rm "$jobs/$W/question"
touch "$tmp/go"; until_ test -s "$jobs/$W/exit"
[[ $(cat "$jobs/$W/exit") == 0 ]] || fail "adopted, and then: $(cat "$jobs/$W/exit" "$jobs/$W/meta")"   # valid_policy held at its end
[[ $(hud me) == *steer* && -z $(hud closed) ]] || fail "the end: me $(hud me), closed $(hud closed)"
as me result steer; [[ $rc == 0 ]] && says "the answer" || fail "result by name"
as closed result steer; [[ $rc == 2 ]] || fail "result by name in the old window"
as me adopt $W; [[ $rc == 2 ]] && says "no running worker" || fail "a worker that is over"
as me retry $W; [[ $rc == 0 ]] || fail "retry after adopt"
R=$(tail -n 1 "$tmp/out"); grep -qx session=me "$checks/$R.policy" && [[ -z $(mark "$R") ]] || fail "the retry belongs to who started it"
until_ test -s "$jobs/$R/exit"; [[ $(cat "$jobs/$R/exit") == 0 && $(hud me | grep -c steer) == 1 ]] || fail "after the retry: $(hud me)"
as me clean --days 0; [[ -z $(ls "$checks") ]] || fail "clean left: $(ls "$checks")"
rm -f "$tmp/go"; echo "ok: a running worker, from adopt to retry"

# stop by name, and the same rules as for cloud jobs.
C=0101-000000-closed-1 O=0101-000000-open-2 U=0101-000000-unknown-3 N=0101-000000-nobody-4
stub $C closed closed; stub $O open open; stub $U unknown codex; stub $N nobody ""
as me adopt $O; [[ $rc == 2 && ! -e $checks/$O.owner ]] && says "a window that is open" || fail "open"
as me adopt $U; [[ $rc == 2 && ! -e $checks/$U.owner ]] && says "may still be open" || fail "unknown is not closed"
as me adopt open --force; [[ $rc == 0 && $(mark $O) == me ]] || fail "--force, open"
as me adopt --force $U; [[ $rc == 0 && $(mark $U) == me ]] || fail "--force, unknown"
as me adopt nobody; [[ $rc == 0 && $(mark $N) == me ]] || fail "nobody's"
: > "$jobs/$C/queued"; as me adopt $C; [[ $rc == 0 && $(mark $C) == me ]] || fail "a queued one"
as me stop open; [[ $rc == 0 && -e $jobs/$O/ctl.stop ]] || fail "stop by name"
beat me 5; as other adopt $C; [[ $rc == 2 && $(mark $C) == me ]] || fail "the owner by now is an open window, whoever started it"
as "" adopt $C; [[ $rc == 2 ]] && says "no session" || fail "without a session"
[[ $(ls "$beats" | wc -l) == 3 ]] || fail "a heartbeat for a window without a HUD"
stub 0101-000000-twin-5 twin closed; stub 0101-000000-twin-6 twin closed
as me adopt twin; [[ $rc == 2 && -z $(mark 0101-000000-twin-5) ]] && says 0101-000000-twin-5 && says 0101-000000-twin-6 || fail "two of a name"
echo 0 > "$jobs/0101-000000-twin-5/exit"; as me adopt twin; [[ $rc == 0 && $(mark 0101-000000-twin-6) == me ]] || fail "the one that still runs is meant"
for bad in "../$C" .checks '*' $'x\e[31m'; do as me adopt "$bad"; [[ $rc == 2 ]] && ! grep -q $'\e' "$tmp/out" || fail "a bad name: $bad"; done
rm -r "$jobs"/0101* "$checks"/0101*; echo "ok: whose workers can be taken"

# What a worker writes into its own meta decides nothing.
stub $O open open; printf 'owner=me\nsession=me\nowner=closed\nsession=closed\n' >> "$jobs/$O/meta"
[[ -z $(hud me "$tmp/repo") && -z $(hud closed) && $(hud open) == *open* ]] || fail "a forged owner in the HUD: $(hud me "$tmp/repo")"
as me questions; as me msg open hi; [[ $rc == 2 ]] && says "another session" || fail "a forged owner in msg"
as me adopt $O; [[ $rc == 2 && ! -e $checks/$O.owner ]] || fail "a forged owner in adopt"
stub $U unknown closed; rm "$checks/$U.policy"; as me adopt $U; [[ $rc == 1 && ! -e $checks/$U.owner ]] || fail "without a launch record"
stub $C closed closed; echo owner=me > "$tmp/forged"; ln -s "$tmp/forged" "$checks/$C.owner"
[[ $(hud closed) == *closed* && -z $(hud me) ]] || fail "a link as the mark"
as me adopt $C; [[ $rc == 0 && ! -L $checks/$C.owner && $(cat "$tmp/forged") == owner=me && $(mark $C) == me ]] || fail "a link was followed"
rm -r "$jobs"/0101* "$checks"/0101*; echo "ok: a forged owner"

# --here and the offer of the HUD: this repository only, of closed windows, from any of its worktrees.
stub $C closed closed "$tmp/tree"; stub $O open open; stub $U unknown codex; stub 0101-000000-else-7 else closed "$tmp/else"
stub 0101-000000-gone-8 gone closed "$tmp/repo/gone"; stub 0101-000000-over-9 over closed; echo 0 > "$jobs/0101-000000-over-9/exit"
[[ $(hud me "$tmp/repo") == '1 job whose window closed · fcc-worker adopt --here' ]] || fail "the offer: $(hud me "$tmp/repo")"
as me adopt; [[ $rc == 0 && $(grep -c 'can be taken →' "$tmp/out") == 1 && ! -e $checks/$C.owner ]] && says $C && says "adopt --here" || fail "the list"
cd "$tmp/else"; as x adopt --here; [[ $rc == 0 && $(mark 0101-000000-else-7) == x && -z $(mark $C) ]] || fail "--here in another repository"
cd "$tmp/repo"; as me adopt --here; [[ $rc == 0 && $(wc -l < "$tmp/out") == 1 && $(mark $C) == me ]] || fail "--here"
[[ $(ls "$checks"/*.owner | wc -l) == 2 && $(hud me "$tmp/repo") != *'whose window'* ]] || fail "--here took too much"
as me adopt --here; [[ $rc == 0 ]] && says "no job of this repository" || fail "nothing left"
rm -r "$jobs"/0101* "$checks"/0101*; echo "ok: --here and the offer"

# A launcher that still waits keeps its worker, also against --force.
sleep 300 & boss=$!; pids+=($boss); ticks=$(sed 's/.*) //' /proc/$boss/stat | cut -d' ' -f20)
stub $C closed closed; echo "launcher=$boss $ticks" > "$checks/$C.launcher"; stub $U wave closed; echo "hud_wave=$boss-1" >> "$jobs/$U/meta"
for id in $C $U; do for words in "" --force; do
  as me adopt $id $words; [[ $rc == 2 && ! -e $checks/$id.owner ]] && says "its launcher is still running" || fail "a live launcher: $id $words"
done; done
as me adopt --here; [[ $rc == 0 && $(grep -c 'its launcher is still running' "$tmp/out") == 2 && -z $(hud me "$tmp/repo") ]] || fail "--here with a live launcher: $(hud me "$tmp/repo")"
echo "launcher=$boss 1" > "$checks/$C.launcher"; [[ $(hud me "$tmp/repo") == '1 job whose'* ]] || fail "another process with that number: $(hud me "$tmp/repo")"
as me adopt $C; [[ $rc == 0 ]] || fail "another process with that number"
kill $boss; wait $boss 2>/dev/null || true; [[ $(hud me "$tmp/repo") == *'1 job whose'* ]] || fail "the launcher is gone: $(hud me "$tmp/repo")"
as me adopt $U; [[ $rc == 0 ]] || fail "the launcher is gone"
rm -r "$jobs"/0101* "$checks"/0101*
printf 'claude | waited | %s | read | look\n' "$tmp/repo" > "$tmp/rows"
FCC_SESSION_ID=closed "$bin/fcc-worker" swarm -w -f "$tmp/rows" > "$tmp/swarm" 2>&1 & boss=$!; pids+=($boss)
begun() { compgen -G "$jobs/*-waited-*/out.json" > /dev/null; }; until_ begun
as me adopt waited --force; [[ $rc == 2 ]] && says "its launcher is still running" || fail "swarm -w"
kill -9 $boss; wait $boss 2>/dev/null || true; as me adopt waited; [[ $rc == 0 ]] || fail "after the end of swarm -w"
FCC_SESSION_ID=closed "$bin/fcc-worker" swarm -f <(sed s/waited/alone/ "$tmp/rows") > "$tmp/swarm" 2>&1 || true
[[ $(ls "$checks"/*.launcher | wc -l) == 1 ]] || fail "nobody waits for a swarm without -w: $(ls "$checks")"
touch "$tmp/go"; echo "ok: a live launcher"

# Two windows at once: one wins. And the worker goes on writing its meta meanwhile: no line of it is lost.
both=()
for n in {1..6}; do
  rm -f "$checks/$C.owner"; stub $C closed closed; beat a 9000; beat b 9000
  (for i in {1..200}; do echo "step=$i" >> "$jobs/$C/meta"; done) & writer=$!
  for w in a b; do { r=0; FCC_SESSION_ID=$w "$bin/fcc-worker" adopt $C > "$tmp/$w" 2>&1 || r=$?; echo $r > "$tmp/$w.rc"; } & both+=($!); done; wait $writer "${both[@]}"; both=()
  [[ $(sort "$tmp/a.rc" "$tmp/b.rc" | xargs) == "0 2" && $(cat "$tmp/$(mark $C).rc") == 0 ]] || fail "two at once: $(cat "$tmp/a" "$tmp/b")"
  [[ $(grep -c '^step=' "$jobs/$C/meta") == 200 ]] || fail "lines of the meta were lost"
done
# It ends while a window waits to take it.
rm "$checks/$C.owner"; exec 7>> "$checks/.adopt"; flock 7
{ r=0; FCC_SESSION_ID=me "$bin/fcc-worker" adopt $C > "$tmp/out" 2>&1 || r=$?; echo $r > "$tmp/me.rc"; } 7>&- & taker=$!
sleep 1; [[ ! -s $tmp/out ]] || fail "it did not wait for the lock"
echo 0 > "$jobs/$C/exit"; exec 7>&-; wait $taker
[[ $(cat "$tmp/me.rc") == 1 && ! -e $checks/$C.owner ]] && says "not running any more" || fail "it ended during the adoption"
echo "ok: two at once, and one that ends"
