#!/usr/bin/env bash
# fcc-worker back: notes the open windows and opens them again after a restart. Made-up processes, transcripts and tmux.
set -euo pipefail
bin=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d); trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp/home" FCC_HOME="$tmp/fcc" FCC_PROC_DIR="$tmp/proc" FCC_PROC_MEMINFO="$tmp/meminfo"
export FCC_LANG=en FCC_BACK_PAUSE=0 LC_ALL=C.UTF-8 PATH="$tmp/path:$PATH"
unset CLAUDE_CONFIG_DIR FCC_CLAUDE_ACCOUNTS FCC_BACK_LAUNCHER FCC_MIN_FREE_MB TMUX TMUX_PANE
mkdir -p "$HOME/.claude" "$tmp/path" "$tmp/proc" "$tmp/work/a dir"
cat > "$tmp/path/tmux" <<SH
#!/bin/sh
echo "\$*" >> "$tmp/tmux.log"
case "\$*" in *list-panes*) printf '%%1\tmain\t3\tPane title\n';; new-window*) echo @7;; esac
SH
chmod +x "$tmp/path/tmux"
echo 'MemAvailable: 16000000 kB' > "$tmp/meminfo"
boot() { echo "btime $1" > "$tmp/proc/stat"; }
fail() { echo "FAIL: $*; exit $rc: $(cat "$tmp/out")"; exit 1; }
back() { rc=0; "$bin/fcc-worker" back "$@" > "$tmp/out" 2>&1 || rc=$?; }
says() { grep -qE -- "$1" "$tmp/out"; }

proc() {  # PID PARENT TTY CONFIG ARG...
  local pid=$1 parent=$2 tty=$3 config=$4; shift 4; mkdir -p "$tmp/proc/$pid"
  printf '%s\0' "$@" > "$tmp/proc/$pid/cmdline"
  printf 'CLAUDE_CONFIG_DIR=%s\0TMUX=/sock,1,0\0TMUX_PANE=%%1\0SECRET=hunter2\0' "$config" > "$tmp/proc/$pid/environ"
  echo "$pid (claude) S $parent 1 1 $tty 0 0 0 0 0 0 0 0 0 0 0 0 0 0 555 0" > "$tmp/proc/$pid/stat"
}
sess() {  # PID CONFIG ID
  mkdir -p "$2/sessions"
  printf '{"sessionId":"%s","procStart":"555","cwd":"%s","kind":"interactive"}' "$3" "$tmp/work/a dir" > "$2/sessions/$1.json"
}
turn() {  # CONFIG ID TIME TYPE CONTENT-JSON [TITLE]
  mkdir -p "$1/projects/p"
  [[ -z ${6:-} ]] || printf '{"type":"custom-title","customTitle":"%s"}\n' "$6" >> "$1/projects/p/$2.jsonl"
  printf '{"type":"%s","timestamp":"%s","message":{"content":%s}}\n' "$4" "$3" "$5" >> "$1/projects/p/$2.jsonl"
}

acc=$HOME/.claude-accounts/secretacct other=$HOME/.claude-accounts/otheracct
run=$HOME/.config/cue/runtime/full@secretacct/claude
mkdir -p "$acc" "$other" "$run"
a=aaaaaaaa-1111 b=bbbbbbbb-2222 c=cccccccc-3333 d=dddddddd-4444 e=eeeeeeee-5555 f=ffffffff-6666
# a: authmux with a cue profile; b: plain, two copies; c..f: plain
proc 100 1 0 "" /usr/bin/node /usr/bin/authmux parallel --run secretacct --cue-profile full -- --resume $a --api-key sk-hunter2
proc 101 100 34816 "$run" claude --resume $a --dangerous
sess 101 "$run" $a
n=102; for id in $b $c $d $e $f; do proc $n 1 34816 "" claude; sess $n "$HOME/.claude" $id; n=$((n + 1)); done
proc 200 1 0 "" claude -p "headless job"; sess 200 "$HOME/.claude" 99999999-headless

turn "$acc" $a 2026-01-01T10:00:00Z user '"TRANSCRIPT-TEXT do it"' 'Title A'
turn "$HOME/.claude" $b 2026-01-01T10:00:00Z user '"old copy"' 'Old title'
turn "$other" $b 2026-01-01T11:00:00Z assistant '[{"type":"text","text":"All done."}]' 'Title B'
turn "$HOME/.claude" $c 2026-01-01T10:00:00Z assistant '[{"type":"tool_use","id":"x"}]' 'Title C'
turn "$HOME/.claude" $d 2026-01-01T10:00:00Z assistant '[{"type":"text","text":"Fixed.\n\nNext, I will run the tests."}]' 'Title D'
turn "$HOME/.claude" $e 2026-01-01T10:00:00Z assistant '[{"type":"text","text":"Should I merge it?"}]' 'Title E'
turn "$HOME/.claude" $e 2026-01-01T10:01:00Z user '"<command-name>/exit</command-name>"'
turn "$HOME/.claude" $f 2026-01-01T10:00:00Z user '[{"type":"tool_result","tool_use_id":"x"}]' 'Title F'

# note: private, only allow-listed words, no headless job, last 10
boot 1000
for _ in $(seq 12); do back note; [[ $rc == 0 ]] || fail note; done
[[ $(ls "$FCC_HOME"/back/*.json | wc -l) == 10 ]] || fail "not 10 notes"
note=$(ls "$FCC_HOME"/back/*.json | tail -1)
[[ $(stat -c %a "$note") == 600 && $(stat -c %a "$FCC_HOME/back") == 700 ]] || fail "note is not private"
! grep -qE 'hunter2|api-key|dangerous|headless|TRANSCRIPT' "$note" || fail "secret or headless job in the note: $(cat "$note")"
grep -q '"account": "secretacct", "profile": "full"' "$note" || fail "launch words: $(cat "$note")"
grep -q '"tmux_session": "main", "tmux_window": "3"' "$note" || fail "tmux place: $(cat "$note")"

# restart: the processes are gone; f is open again, by its --resume id alone
sleep 0.2; boot $(($(date +%s) + 1)); sleep 1.2
rm -rf "$tmp"/proc/[0-9]*
proc 300 1 34816 "" claude --resume $f
for _ in $(seq 12); do back note; done   # notes after the restart never push out the one before it
sess 300 "$HOME/.claude" $f
for _ in $(seq 12); do back note; done
rm "$HOME/.claude/sessions/300.json"
back
[[ $rc == 0 ]] || fail list
says '^aaaaaaaa +Title A .*unfinished: your message has no answer' || fail a
says '^bbbbbbbb +Title B .*waits for you' || fail "b: not the newest copy"
says '^cccccccc +Title C .*unfinished: a tool call was cut off' || fail c
says '^dddddddd +Title D .*unfinished: it had announced a next step' || fail d
says '^eeeeeeee +Title E .*waits for you' || fail e
! says 'ffffffff|TRANSCRIPT|secretacct|otheracct|Should I|run the tests' || fail "open session or private text listed"

# without tmux: commands only; b runs on the account that holds its newest copy
back --open $a bbbbbbbb
says "cd '$tmp/work/a dir' && authmux parallel --run secretacct --cue-profile full -- --resume $a\$" || fail "command a"
says "authmux parallel --run otheracct -- --resume $b\$" || fail "command b"
back --open cccccccc; says "&& env -u CLAUDE_CONFIG_DIR claude --resume $c\$" || fail "command c"
FCC_BACK_LAUNCHER='mine --who {account} --p {profile} {id}' back --open cccccccc
says "&& mine $c\$" || fail "own launcher"
back --open nosuchid; [[ $rc == 2 ]] || fail "unknown id"
[[ ! -e $tmp/tmux.log ]] || ! grep -q new-window "$tmp/tmux.log" || fail "opened without tmux"

# in tmux: 4 panes in a window, nothing typed into them, open ones skipped
export TMUX=/sock,1,0; : > "$tmp/tmux.log"
back --open
[[ $rc == 0 ]] || fail open
[[ $(grep -c '^new-window' "$tmp/tmux.log") == 2 && $(grep -c '^split-window' "$tmp/tmux.log") == 3 ]] || fail "panes: $(cat "$tmp/tmux.log")"
! grep -qE "send-keys|paste-buffer|$f" "$tmp/tmux.log" || fail "sent text or opened an open one"
: > "$tmp/tmux.log"; proc 301 1 34816 "" sh -c "claude --resume $c"
back --open cccccccc; [[ $rc == 2 && ! -s $tmp/tmux.log ]] || fail "opened twice"

# no memory: nothing is opened
echo 'MemAvailable: 1000 kB' > "$tmp/meminfo"
back --open; [[ $rc == 1 && ! -s $tmp/tmux.log ]] && says 'low memory: 4 windows left' || fail memory

FCC_LANG=hu back; says 'rád vár' && says 'befejezetlen' || fail Hungarian
back --timer; says '^OnUnitActiveSec=5min' && says 'fcc-worker" back note' || fail timer
[[ ! -e $HOME/.config/systemd ]] || fail "installed the timer"
echo "ok: fcc-worker back"
