#!/usr/bin/env bash
# fcc-worker adopt: a window takes over jobs of nobody or of a closed window. Only records in a folder: no Claude, no network, no model.
set -euo pipefail
bin=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d); trap 'rm -rf -- "$tmp"' EXIT
export HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR=$bin FCC_LANG=en FCC_GALLERY=off FCC_SERVER_POLL=9999 GIT_CONFIG_GLOBAL="$tmp/gitconfig"
unset FCC_HOME FCC_SESSION_ID CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID TMUX TMUX_PANE
printf '[user]\n name = t\n email = t@t\n' > "$tmp/gitconfig"
list=$tmp/jobs/.server cloud=$tmp/jobs/.cloud beats=$tmp/jobs/.windows; mkdir -p "$list" "$cloud" "$beats"; touch "$list/.asked"
fail() { echo "FAIL: $*; exit $rc: $(cat "$tmp/out")"; exit 1; }
adopt() { local me=$1; shift; rc=0; FCC_SESSION_ID=$me "$bin/fcc-worker" adopt "$@" > "$tmp/out" 2>&1 || rc=$?; }   # WINDOW …
says() { grep -qF -- "$1" "$tmp/out"; }
of() { sed -n 's/^session=//p' "$list/$1"; }
beat() { touch -d "$2 seconds ago" "$beats/$(printf %s "$1" | sha256sum | cut -c1-32)"; }   # WINDOW AGE
job() {  # ID NAME SESSION STATE [DIR]
  printf 'script=%s\ndir=%s\nname=%s\nsession=%s\nmodel=sonnet\naccess=write\nasked=x\nstate=%s\nsince=5\nahead=2\nseen=7\n' \
    "$bin/fcc-cloud" "${5:-$tmp/repo}" "$2" "$3" "$4" > "$list/$1"
}
for r in repo else; do git init -q "$tmp/$r"; git -C "$tmp/$r" commit -q --allow-empty -m first; done
git -C "$tmp/repo" worktree add -q "$tmp/tree"; cd "$tmp/repo"
beat open 5; beat closed 601
N=0101-000000-nobody-0001 C=0101-000000-closed-0002 O=0101-000000-open-0003 U=0101-000000-unknown-0004 rc=0

job $N nobody "" running; job $C closed closed running; job $O open open running; job $U unknown codex running
cp "$list/$N" "$tmp/before"
adopt me nobody; [[ $rc == 0 && $(of $N) == me ]] && says "taken → $N (nobody)" || fail "a job of nobody, by its name"
diff <(grep -v ^session= "$tmp/before") <(grep -v ^session= "$list/$N") > /dev/null || fail "another line of the record changed"
adopt me $N; [[ $rc == 0 && $(of $N) == me ]] && says "already of this window" || fail "mine already"
adopt me $C; [[ $rc == 0 && $(of $C) == me ]] || fail "a job of a closed window"
adopt me $O; [[ $rc == 2 && $(of $O) == open ]] && says "a window that is open" || fail "a job of an open window"
adopt me $U; [[ $rc == 2 && $(of $U) == codex ]] && says "may still be open" || fail "no heartbeat is not closed"
adopt me $O --force; [[ $rc == 0 && $(of $O) == me ]] || fail "--force, open"
adopt me --force unknown; [[ $rc == 0 && $(of $U) == me ]] || fail "--force, unknown"
[[ $(ls "$beats" | wc -l) == 2 ]] || fail "a window without a HUD got a heartbeat, it would soon count as closed"
sed -i '/^session=/d' "$list/$N"; adopt me $N; [[ $rc == 0 && $(of $N) == me ]] || fail "a record without session="
job $N nobody "" done; adopt me $N; [[ $rc == 0 && $(of $N) == me ]] && grep -qx state=done "$list/$N" || fail "a finished job by its id"
echo "ok: one job, by id and by name"

job 0101-000000-twin-0005 twin "" running; job 0101-000000-twin-0006 twin "" running
adopt me twin; [[ $rc == 2 && -z $(of 0101-000000-twin-0005) ]] && says 0101-000000-twin-0005 && says 0101-000000-twin-0006 || fail "a name of two jobs"
sed -i 's/^state=.*/state=done/' "$list/0101-000000-twin-0005"; adopt me twin
[[ $rc == 0 && $(of 0101-000000-twin-0006) == me && -z $(of 0101-000000-twin-0005) ]] || fail "a name used before: the open job is meant"
adopt "" $C; [[ $rc == 2 ]] && says "no session" || fail "without a session"
for words in "" --here; do adopt "" $words; [[ $rc == 2 ]] || fail "without a session: '$words'"; done
for words in "--here $C" "--here --force" --force "a b" --all; do adopt me $words; [[ $rc == 2 ]] && says usage || fail "wrong use: $words"; done
for bad in $'no\e[31m\nbody' "../.server/$N" '*' none; do adopt me "$bad"; [[ $rc == 2 ]] && ! grep -q $'\e' "$tmp/out" || fail "a bad name: $bad"; done
job $C $'clo\e[31msed' closed running; adopt me $C; [[ $rc == 0 ]] && ! grep -q $'\e' "$tmp/out" || fail "control characters in a record"
rm "$list"/0101*

echo "ok: what is refused"

# --here: the open jobs of this repository, from any of its worktrees, that are nobody's or of a closed window.
job $N nobody "" queued; job $C closed closed lost "$tmp/tree"; job $O open open running; job $U unknown codex running
job 0101-000000-over-0007 over "" done; job 0101-000000-else-0008 else "" running "$tmp/else"; job 0101-000000-mine-0009 mine me running
job 0101-000000-gone-000a gone "" checking "$tmp/gone"; mkdir -p "$cloud/0101-000000-gone-000a"; echo "store=$tmp/repo/.git" > "$cloud/0101-000000-gone-000a/job"
job 0101-000000-ended-000b ended "" running; mkdir -p "$cloud/0101-000000-ended-000b"; echo done > "$cloud/0101-000000-ended-000b/state"
job 0101-000000-nodir-000c nodir "" running; sed -i '/^dir=/d' "$list/0101-000000-nodir-000c"
cp -r "$list" "$tmp/records"
adopt me; [[ $rc == 0 && $(grep -c 'can be taken →' "$tmp/out") == 3 ]] && says $N && says $C && says gone-000a && says "adopt --here" || fail "the list"
diff -r "$tmp/records" "$list" > /dev/null || fail "the list wrote something"
cd "$tmp/tree"; adopt me --here
[[ $rc == 0 && $(wc -l < "$tmp/out") == 3 && $(of $N)$(of $C)$(of 0101-000000-gone-000a) == mememe ]] || fail "--here"
[[ $(of $O)$(of $U)$(of 0101-000000-over-0007)$(of 0101-000000-else-0008)$(of 0101-000000-ended-000b)$(of 0101-000000-nodir-000c) == opencodex ]] || fail "--here took too much"
adopt me --here; [[ $rc == 0 ]] && says "no job of this repository" || fail "nothing left"
cd "$tmp"; adopt me --here; [[ $rc == 2 ]] || fail "outside a repository"; cd "$tmp/repo"
echo "ok: --here"

# Two at once: one wins, also when its HUD was not drawn for a while. The other jobs' records stay whole.
for n in {1..8}; do
  job $C closed closed running; beat a 9000; beat b 9000
  for w in a b; do { r=0; FCC_SESSION_ID=$w "$bin/fcc-worker" adopt $C > "$tmp/$w" 2>&1 || r=$?; echo $r > "$tmp/$w.rc"; } & done; wait
  [[ $(sort "$tmp/a.rc" "$tmp/b.rc" | xargs) == "0 2" && $(cat "$tmp/$(of $C).rc") == 0 ]] || fail "two at once: $(cat "$tmp/a" "$tmp/b")"
done
echo "ok: two windows at once"

# The question of a cloud worker goes to the window that took it: in `questions`, and through cue.
ask=0101-000000-nobody-0001; job $ask nobody closed running; mkdir -p "$cloud/$ask"
echo "{\"id\":\"0123abcd\",\"at\":$(date +%s),\"text\":\"Red or blue?\",\"until\":$(($(date +%s) + 900))}" > "$cloud/$ask/question"
new=aaaaaaaa-1111-4111-8111-111111111111
cat > "$tmp/cue" <<STUB
#!/usr/bin/env bash
if [[ \$2 == list ]]; then echo '{"agents":[{"id":"$new","pid":$$,"agent":"claude","profile":"p","cwd":"/","since":1}]}'
else echo "\$*" > "$tmp/sent"; cat > "$tmp/told"; echo '{"id":"x","to":"$new","state":"delivered"}'; fi
STUB
chmod +x "$tmp/cue"; export FCC_CUE_BIN=$tmp/cue
! bash "$bin/fcc-cue" question $ask > "$tmp/out" 2>&1 || fail "the question went to a window that is not its own"
[[ $(FCC_SESSION_ID=$new "$bin/fcc-worker" questions) == "no open questions" ]] || fail "questions before"
adopt $new $ask; [[ $rc == 0 ]] || fail "adopt with a question"
[[ $(FCC_SESSION_ID=$new "$bin/fcc-worker" questions) == *"Red or blue?"* ]] || fail "questions after"
bash "$bin/fcc-cue" question $ask > "$tmp/out" 2>&1 || fail "cue"; grep -qF -- "--to $new" "$tmp/sent" && grep -q 'Red or blue?' "$tmp/told" || fail "the question did not arrive"
echo "ok: questions"

# A worker of this machine that does not run is no job that can be taken (those that run: adopt-local.sh).
mkdir -p "$tmp/jobs/0101-000000-local"; printf 'name=local\nsession=\n' > "$tmp/jobs/0101-000000-local/meta"
adopt me local; [[ $rc == 2 ]] && grep -qx session= "$tmp/jobs/0101-000000-local/meta" || fail "a worker of this machine"
[[ $("$bin/fcc-worker" help) == *"adopt ["* ]] || fail "not in the help"
echo "ok: help"
