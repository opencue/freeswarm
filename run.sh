#!/usr/bin/env bash
id=1231-174233-test-0560-6f42 sha=0e14b2d8a955f63cfcc3951791175b8955abd3d2 cmd=command\ -v\ bwrap\ \>/dev/null\ \|\|\ \(sudo\ apt-get\ install\ -y\ bubblewrap\ \|\|\ apt-get\ install\ -y\ bubblewrap\)\ \>/dev/null\ 2\>\&1\;\ mkdir\ -p\ /tmp/stub\;\ command\ -v\ claude\ \>/dev/null\ \|\|\ \{\ printf\ \'#\!/bin/sh\\n\'\ \>\ /tmp/stub/claude\;\ chmod\ +x\ /tmp/stub/claude\;\ export\ PATH=/tmp/stub:\$PATH\;\ \}\;\ bash\ tests/main-health.sh secs=1800 every=30
work=$PWD
number=$1 apart=$2 last=$3 repo=$4
# The result goes out from a repository of its own: a test may do what it likes with the folder and the repository it runs in.
cp -r tree/.git own && own() { git --git-dir="$work/own" "$@"; } || exit 1
export GIT_AUTHOR_NAME=fcc-cloud GIT_AUTHOR_EMAIL=fcc-cloud@localhost GIT_COMMITTER_NAME=fcc-cloud GIT_COMMITTER_EMAIL=fcc-cloud@localhost
# One date for all: what is said again is the same commit, also when it had arrived the first time and GitHub's answer was lost.
GIT_AUTHOR_DATE="$(date +%s) +0000"; export GIT_AUTHOR_DATE GIT_COMMITTER_DATE=$GIT_AUTHOR_DATE
branch=refs/heads/fcc-cloud/$id rc=none   # not a code of the command: no result

say() {  # STATE FILE TEXT: the newest commit of the branch. With the lease nothing comes back that the caller has deleted.
  local tree new
  tree=$(printf '100644 blob %s\tlog\n' "$(own hash-object -w "$2")" | own mktree) &&
    new=$(own commit-tree "$tree" -p "$last" -m "FCC-CLOUD $id $1" -m "$3") &&
    timeout 120 git --git-dir="$work/own" push -q --no-verify --force-with-lease="$branch:$last" origin "$new:$branch" 2> "$work/push" ||
    [ "$(timeout 30 git --git-dir="$work/own" ls-remote origin "$branch" 2> /dev/null | cut -f1)" = "${new:-none}" ] || return 1   # it had arrived, only the answer was lost
  last=$new
}
# Nothing runs before the caller can see that it does: he may have gone meanwhile, and asked somewhere else.
echo > "$work/none"; text=; [ -n "$apart" ] || text=alone=1   # no other test may come to this machine
say started "$work/none" "$text" || { sleep 10; say started "$work/none" "$text"; } || { sleep 20; say started "$work/none" "$text"; } ||
  exit 1
gone() { local there t=$((${end:-SECONDS + 15} - SECONDS)); (( t > 0 && t < 15 )) || t=15; there=$(timeout "$t" git --git-dir="$work/own" ls-remote origin "$branch" 2>/dev/null) && [ -z "$there" ] && touch "$work/gone"; }
# Into the clone of the session, whose objects this one borrows: the next test of this machine has them already.
if timeout 600 flock "$repo/fcc-cloud.lock" git --git-dir="$repo" -c gc.auto=0 -c maintenance.auto=false fetch -q --no-tags --no-write-fetch-head \
     origin "+$sha:refs/fcc-cloud/$sha" && git -C tree checkout -q --detach "$sha"; then
  ! gone || exit 1
  end=$((SECONDS + secs))
  if [ -n "$apart" ]; then runner=(bash "$apart" "$work" "$cmd" "$number")
  else runner=(env -C tree bash -c "$cmd"); echo yes > "$work/ready"; fi
  env -u GIT_AUTHOR_DATE -u GIT_COMMITTER_DATE setsid "${runner[@]}" < /dev/null & run=$!
  ( while :; do   # its time is over, or the caller has gone and taken the branch with him
      (( SECONDS < end )) || { touch "$work/late"; break; }
      sleep $((end - SECONDS < every ? end - SECONDS : every))
      (( SECONDS >= end )) || ! gone || break
    done
    kill -TERM -- "-$run"; sleep 15; kill -KILL -- "-$run" ) 2>/dev/null & watch=$!
  wait "$run"; rc=$?
  kill "$watch" 2>/dev/null; kill -KILL -- "-$run" 2>/dev/null   # nothing of it stays behind
  [ ! -e "$work/gone" ] || exit 1
  [ -s "$work/ready" ] || { echo "[fcc-cloud] it could not be kept apart from the other tests, so it did not run: no result"; rc=none; }
  (( SECONDS <= end )) && [ ! -e "$work/late" ] || { echo "[fcc-cloud] stopped after $secs s: no result"; rc=none; }
else echo "[fcc-cloud] the commit could not be checked out: no result"; fi
state=failed; [ "$rc" != 0 ] || state=done
usage=$(python3 -c 'import glob,json,os;u={};[u.__setitem__(m["id"],m["usage"]) for f in glob.glob((os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude"))+"/projects/**/*.jsonl",recursive=True) for l in open(f) for m in [json.loads(l).get("message")] if isinstance(m,dict) and m.get("usage") and m.get("id")];s=lambda k:sum(x.get(k) or 0 for x in u.values());print("USAGE messages=%d output=%d input=%d cache_write=%d cache_read=%d"%(len(u),s("output_tokens"),s("input_tokens"),s("cache_creation_input_tokens"),s("cache_read_input_tokens")))' 2>/dev/null)
text=$(printf 'exit=%s\nhead=%s\nseconds=%s\nnumber=%s\n%s' "$rc" "$sha" "$SECONDS" "$number" "$usage")
size=$(stat -c %s "$work/log")
{ [ "$size" -le 5000000 ] || echo "[fcc-cloud] the first $((size - 5000000)) bytes of the output are left out"; tail -c 5000000 "$work/log"; } > "$work/told"
for try in 1 2 3 4 5 6; do
  say "$state" "$work/told" "$text" && break
  # GitHub refuses a log that looks as if it held a secret: then the exit code comes back without it.
  [ "$try" != 3 ] || { echo "(the output could not be pushed)"; grep '^remote:' "$work/push"; } > "$work/told"
  sleep $((try * 5))
done
