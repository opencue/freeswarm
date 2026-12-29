#!/usr/bin/env bash
# The OWNS check against the workers of other windows and earlier swarms.
# Claude and the launchers are fakes: no network, no model.
set -euo pipefail
export LC_ALL=C.UTF-8
unset CLAUDE_CONFIG_DIR CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID FCC_OWNS FCC_HOME FCC_GALLERY_DIR
bin=$(realpath "$(dirname "$0")/../bin") worker=$bin/fcc-worker
tmp=$(mktemp -d)
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf -- "$tmp"' EXIT
export HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$tmp/bin" FCC_GALLERY=off FCC_SERVER_POLL=0 FCC_MIN_FREE_MB=0 GIT_CONFIG_GLOBAL=/dev/null
unset TMUX TMUX_PANE FCC_SERVER_WORKER FCC_SERVER_MODEL FCC_CLOUD_MODEL
export FCC_CLAUDE_BIN="$tmp/bin/claude" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
fail() { echo "FAIL: $*"; [[ ! -f $tmp/err ]] || cat "$tmp/err"; exit 1; }
mkdir -p "$tmp/bin" "$FCC_WORKER_DIR/.server"
cat > "$tmp/bin/fcc-cloud" <<'STUB'
#!/usr/bin/env bash
case $1 in
  check) ;;
  swarm) n=$(($(cat "$HOME/n" 2>/dev/null || echo 0) + 1)); echo "$n" > "$HOME/n"
    id=$(printf '1224-1900%02d-%s-00a%s' "$n" "$(cut -d' ' -f1 "$3")" "$n")
    printf '%s\tqueued\t0\t-\tx\n' "$id" >> "$HOME/states"; echo "$id" ;;
  status) echo x >> "$HOME/asked"; sleep "$(cat "$HOME/slow" 2>/dev/null || echo 0)"; cat "$HOME/states" 2>/dev/null || true ;;
esac
STUB

# Two clones of one repository, written differently in origin, and another repository.
for r in one two other; do git init -q "$tmp/$r"; mkdir -p "$tmp/$r/api/src"; git -C "$tmp/$r" commit -q --allow-empty -m x; done
git -C "$tmp/one" remote add origin https://user:secret@Example.com/org/shop.git
git -C "$tmp/two" remote add origin git@example.com:org/shop
git -C "$tmp/other" remote add origin https://example.com/org/else.git
git -C "$tmp/two" worktree add -q "$tmp/tree" -b side
mkdir -p "$tmp/tree/api/src"

shop=$(printf example.com/org/shop | sha256sum | cut -c1-24)
row() { printf 'cloud | %s | %s | write | OWNS: %s\n' "$1" "$2" "$3" > "$tmp/tasks"; }  # NAME DIR PATHS
swarm() { FCC_SESSION_ID=${session:-mine} "$worker" swarm -f "$tmp/tasks" "$@" > "$tmp/out" 2> "$tmp/err"; }
record() {  # ID REPODIR PATH [NAME] [REPO]: a running local worker of another window
  local w=$FCC_WORKER_DIR/$1
  mkdir -p "$w"; sleep 300 & pids+=($!)
  echo $! > "$w/pid"
  printf 'started=1\nsession=theirs\nname=%s\nowns_repo=%s\nowns=%s\n' "${4:-$1}" "$shop" "$3" > "$w/meta"
}

# A local worker through swarm keeps its paths, relative to the root, and the repository without credentials.
printf '#!/bin/sh\nexec sleep 30\n' > "$tmp/bin/claude"; chmod +x "$tmp/bin/claude"
for f in fcc-accounts fcc-diag fcc-learn; do ln -s "$bin/$f" "$tmp/bin/$f"; done
printf 'claude | shop-api | %s | write | OWNS: src/x.ts\n' "$tmp/one/api" > "$tmp/tasks"
PATH="$tmp/bin:$PATH" session=theirs swarm || fail "local start"
w=$(echo "$FCC_WORKER_DIR"/*shop-api*/)
grep -qx "owns_repo=$shop" "$w/meta" && grep -qx 'owns=api/src/x.ts' "$w/meta" || fail "meta: $(cat "$w/meta")"
! grep -q secret "$w/meta" || fail "credentials in the record"

# Named from another worktree of the other clone; a folder against a file inside it. It still starts.
row api "$tmp/tree" api/
swarm || fail "a warning must not stop the swarm"
grep -qx 'warning: line 1 (api) and the running worker shop-api (of another window) both own api/src/x.ts: whoever is second has to merge' "$tmp/err" || fail "warning"
a=$(grep -o '1224-[0-9]*-api-00a[0-9]*' "$tmp/out")
grep -qx 'owns=api' "$FCC_WORKER_DIR/.server/.$a.owns" || fail "cloud record"
echo "ok: another window, other worktree, folder against file"

# A queued cloud job counts, and --strict-owns starts nothing.
touch "$w/ctl.stop"; echo 130 > "$w/exit"
row again "$tmp/two" api/src/x.ts
rc=0; swarm --strict-owns || rc=$?
[[ $rc == 2 && $(cat "$tmp/n") == 1 && ! -s $tmp/out ]] || fail "strict: exit $rc"
grep -qx 'error: line 1 (again) and the queued worker api (of an earlier swarm) both own api/src/x.ts: whoever is second has to merge' "$tmp/err" || fail "queued cloud job"
echo "ok: queued cloud job, strict"

row far "$tmp/other" api/src/x.ts
swarm --strict-owns && [[ ! -s $tmp/err ]] || fail "another repository"
echo "ok: another repository is not named"

# Finished (done, failed, stopped, lost) cloud jobs and finished, stopped or dead local workers do not count.
rm -f "$FCC_WORKER_DIR"/.server/.*.owns
n=0
for state in done failed stopped lost; do
  n=$((n + 1)); id=1224-10000$n-old-00a1
  printf 'name=old\nstate=%s\n' "$state" > "$FCC_WORKER_DIR/.server/$id"
  printf 'owns_repo=%s\nowns=api\n' "$shop" > "$FCC_WORKER_DIR/.server/.$id.owns"
done
record finished "$tmp/one" api; echo 0 > "$FCC_WORKER_DIR/finished/exit"
record dead "$tmp/one" api; echo 999999999 > "$FCC_WORKER_DIR/dead/pid"
row clean "$tmp/two" api/src/x.ts
swarm --strict-owns && [[ ! -s $tmp/err ]] || fail "a worker that is over was counted"
echo "ok: finished, stopped and dead ones do not count"

# A launcher that hangs keeps no swarm waiting: a warning asks nobody, --strict-owns only when it would refuse.
id=1224-200001-slow-00a1
printf 'script=%s\ndir=%s\nname=slow\nstate=running\nsince=1\n' "$tmp/bin/fcc-cloud" "$tmp/two" > "$FCC_WORKER_DIR/.server/$id"
printf 'owns_repo=%s\nowns=api\n' "$shop" > "$FCC_WORKER_DIR/.server/.$id.owns"
echo 20 > "$tmp/slow"; rm -f "$tmp/asked"
printf 'claude | near | %s | write | OWNS: api/a.ts\n' "$tmp/two" > "$tmp/tasks"
PATH="$tmp/bin:$PATH" swarm || fail "start beside a hanging launcher"
grep -q 'running worker slow' "$tmp/err" && [[ ! -e $tmp/asked ]] || fail "a warning asked the server"
printf 'claude | off | %s | write | OWNS: docs/a.md\n' "$tmp/two" > "$tmp/tasks"
PATH="$tmp/bin:$PATH" swarm --strict-owns && [[ ! -e $tmp/asked ]] || fail "strict asked without an overlap"
# With an overlap it asks, and a job the launcher no longer knows is over.
rm -f "$tmp/slow"; for w in "$FCC_WORKER_DIR"/*-near-*/; do touch "$w/ctl.stop"; echo 130 > "$w/exit"; done
row over "$tmp/two" api/a.ts
swarm --strict-owns && [[ -s $tmp/asked ]] || fail "strict refused for a job that is over"
echo "ok: the server is asked only when it matters"

# A damaged record costs only itself.
rm -f "$FCC_WORKER_DIR"/.server/.*.owns
mkdir "$FCC_WORKER_DIR/odd"; printf 'started=\302\262\nowns_repo=z\nowns=z\n' > "$FCC_WORKER_DIR/odd/meta"
row odd "$tmp/two" z/a.ts
swarm --strict-owns && [[ ! -s $tmp/err ]] || fail "a damaged record"
echo "ok: a damaged record"

# Text from a record reaches the terminal without control characters; at most five lines.
rm -f "$FCC_WORKER_DIR"/.server/.*.owns
record evil "$tmp/one" lib $'bad\e[31m\a\rname $(touch '"$tmp"'/pwned)'
for i in 1 2 3 4 5 6; do record "w$i" "$tmp/one" lib; done
row lib "$tmp/two" lib/a.ts
swarm || fail "seven overlaps"
grep -q 'worker bad\[31mname \$(touch' "$tmp/err" && [[ ! -e $tmp/pwned ]] || fail "record text"
! grep -q $'[\e\a\r]' "$tmp/err" || fail "control characters"
[[ $(grep -c '^warning:' "$tmp/err") == 5 ]] && grep -qx 'and 2 more' "$tmp/err" || fail "five lines"
echo "ok: control characters, five lines"

rm -rf "$FCC_WORKER_DIR"; mkdir -p "$FCC_WORKER_DIR"
(cd "$FCC_WORKER_DIR" && seq 5000 | sed 's/^/old-/' | xargs mkdir && for d in old-*; do : > "$d/exit"; done)
row fast "$tmp/two" lib/a.ts
start=$(date +%s%N); swarm --strict-owns || fail "5000 finished"; took=$((($(date +%s%N) - start) / 1000000))
(( took < 2000 )) || fail "5000 finished workers: $took ms"
echo "ok: 5000 finished folders, $took ms"
