#!/usr/bin/env bash
# fcc-worker ship --when-over and --onto, in the made-up world of tests/ship.sh. `tests/ship-when-over.sh CASE` runs one.
set -euo pipefail
here=$(realpath "$(dirname "$0")")
src=$(realpath "$here/../bin")
cases=(over asks twice failed allfailed onto expired)
if (( ! $# )); then
  bad=0
  for c in "${cases[@]}"; do bash "$0" "$c" || { echo "FAIL: case $c"; bad=1; }; done
  exit "$bad"
fi
# The fakes, the repositories and job, ship, fail: everything of tests/ship.sh before its cases.
eval "$(sed -n '/^tmp=$(mktemp -d)$/,/^case \$1 in$/p' "$here/ship.sh" | sed '$d')"
export FCC_HOME=$tmp/home FCC_SHIP_LOOK=1 FCC_LANG=en CLAUDE_CODE_SESSION_ID=window-0001 FCC_CUE_BIN="$tmp/cue"
cat > "$tmp/cue" <<'STUB'
#!/usr/bin/env bash
case $2 in
  list) echo '{"agents":[{"id":"test"}]}' ;;
  send) { echo "--- $*"; cat; echo; } >> "$FAKE/sent"; echo '{"state":"delivered","id":"m1"}' ;;
esac
STUB
chmod +x "$tmp/cue"
log() { cat "$cloud"/.ship/*/when-over.log 2>/dev/null; }
told() { soon '[[ -f $tmp/sent ]]' || { log; fail "no message"; }; sleep 1; [[ $(grep -c '^--- ' "$tmp/sent") == 1 ]] || fail "more than one message"; }
free_() { soon "flock -n '$cloud/$1/.when-over' true" || fail "the waiter stays"; }
open_job() { job "$1" done "$2"; rm "$cloud/$id/state"; }   # its work is there, its record does not say yet that it is over

case $1 in
over)
  job w-a done 'echo a > a'; open_job w-b 'echo b > b'; b=$id; printf 'session=test\nstate=running\n' >> "$tmp/jobs/.server/$b"
  sed -i "s/^started=.*/started=$(date +%s)/" "$cloud/$b/job"; echo 'time=3600' >> "$cloud/$b/job"
  # In a session of its own, which is then killed: as when the window is closed.
  setsid -w bash -c '"$0" ship w -c t --when-over > "$1" 2>&1; echo $$ > "$1.pid"' "$worker" "$tmp/out" || fail "the start"
  kill -HUP -- "-$(cat "$tmp/out.pid")" 2>/dev/null || true
  grep -q 'Waiting in the background for 2 job' "$tmp/out" || fail "what it says"
  sleep 3; [[ ! -e $tmp/sent && ! -e $tmp/gh.log ]] || fail "it did not wait"
  echo done > "$cloud/$b/state"; told; free_ "$b"
  grep -q 'done, nothing is merged' "$tmp/sent" && grep -q 'https://github.com/o/r/pull/7' "$tmp/sent" && grep -q -- '- t: green' "$tmp/sent" &&
    grep -q 'Missing: nothing' "$tmp/sent" && grep -q -- '--to test ' "$tmp/sent" || fail "the message: $(cat "$tmp/sent")"
  ! grep -q 'the task of\|did w-a' "$tmp/sent" || fail "a task or a report in the message"; unmerged ;;
asks)
  # Nobody else asks for these jobs: one has a record of the line, one has none. The waiter finds their end itself.
  open_job w-a 'echo a > a'; a=$id; open_job w-b 'echo b > b'; b=$id
  for id in "$a" "$b"; do sed -i "s/^started=.*/started=$(date +%s)/" "$cloud/$id/job"; echo 'time=3600' >> "$cloud/$id/job"; done
  printf 'script=%s\ndir=%s\nsession=test\nstate=running\n' "$tmp/bin/fcc-cloud" "$repo" >> "$tmp/jobs/.server/$a"; rm "$tmp/jobs/.server/$b"
  ship "$a" "$b" -c t --when-over; [[ $rc == 0 ]] || fail "start ($rc)"; told
  grep -q 'done, nothing is merged' "$tmp/sent" && [[ $(cat "$cloud/$a/state")$(cat "$cloud/$b/state") == donedone ]] || fail "the message: $(cat "$tmp/sent")" ;;
twice)
  job w-a done 'echo a > a'; a=$id; open_job w-b 'echo b > b'; b=$id
  sed -i "s/^started=.*/started=$(date +%s)/" "$cloud/$b/job"; echo 'time=3600' >> "$cloud/$b/job"; printf 'state=running\n' >> "$tmp/jobs/.server/$b"
  FCC_LANG=hu ship w -c t --when-over; [[ $rc == 0 ]] || fail "first ($rc)"
  ship w --when-over; [[ $rc == 0 ]] && grep -q 'no second one' "$tmp/out" || fail "second by word"
  ship "$a" --when-over; [[ $rc == 0 ]] && grep -q 'no second one' "$tmp/out" || fail "second by id"
  echo done > "$cloud/$b/state"; told; grep -q 'kész, semmi nincs beolvasztva' "$tmp/sent" || fail "in Hungarian: $(cat "$tmp/sent")"
  [[ $(count review) == 1 && $(grep -c 'pr create' "$tmp/gh.log") == 1 ]] || fail "shipped twice" ;;
failed)
  job w-a done 'echo a > a'; job w-b failed 'echo b > b'; b=$id; job w-c lost :; c=$id
  ship w -c t --merge --when-over; [[ $rc == 0 ]] || fail "start ($rc)"; told; unmerged
  grep -q 'pull request is there, but something is missing' "$tmp/sent" && grep -q "w-b ($b): failed" "$tmp/sent" && grep -q "w-c ($c): lost" "$tmp/sent" || fail "the message: $(cat "$tmp/sent")"
  grep -q 'Left out' "$tmp/body" && ! grep -q 'pr merge' "$tmp/gh.log" || fail "merged or not named" ;;
allfailed)
  job w-a failed :; a=$id
  ship w -c t --merge --when-over; told; unmerged
  grep -q 'it did not work' "$tmp/sent" && grep -q "w-a ($a): failed" "$tmp/sent" && grep -q 'no pull request' "$tmp/sent" || fail "the message: $(cat "$tmp/sent")" ;;
onto)
  git checkout -qb prepared; echo prep > prepared-file; git add -A; git commit -qm prepared; git push -q origin prepared; git checkout -q main
  prepared=$(git rev-parse prepared); base=$prepared; pair; base=$(git rev-parse main)
  ship w -c t --onto nothing-there; [[ $rc != 0 ]] || fail "a branch that is not there"
  ship w -c t --onto prepared -b prepared; [[ $rc == 2 ]] || fail "-b on the branch itself ($rc)"
  ship w -c t --onto prepared; [[ $rc == 0 ]] || fail "onto ($rc)"
  git merge-base --is-ancestor "$prepared" "$(head_)" && [[ $(git show "$(head_):prepared-file")$(git show "$(head_):a") == prepa ]] || fail "not on the prepared branch"
  [[ $(git ls-remote origin refs/heads/prepared | cut -f1) == "$prepared" ]] || fail "the prepared branch was pushed to"
  grep -qF "git diff $base $(head_)" "$tmp"/brief.*-review-* && grep -q 'Starts from the branch `prepared`' "$tmp/body" || fail "review or text"
  first=$(head_)
  ship w -c t; [[ $rc == 0 && $(head_) == "$first" && $(count review) == 1 ]] || fail "started again without --onto ($rc)"
  "$worker" gather 0101-000001-w-a-0001 --onto prepared -b swarm/plain --no-pr > "$tmp/out" 2>&1 && git merge-base --is-ancestor "$prepared" swarm/plain || fail "gather --onto" ;;
expired)
  open_job w-a 'echo a > a'; a=$id; sed -i "s/^started=.*/started=$(date +%s)/" "$cloud/$a/job"; echo 'time=3600' >> "$cloud/$a/job"
  printf 'state=running\n' >> "$tmp/jobs/.server/$a"
  FCC_SHIP_WHEN_MAX=3 ship w --when-over; told; free_ "$a"
  grep -q 'the time to wait is up' "$tmp/sent" && grep -q "w-a ($a): not over yet" "$tmp/sent" && [[ ! -e $tmp/gh.log ]] || fail "the message: $(cat "$tmp/sent")" ;;
esac
echo "ok: $1"
