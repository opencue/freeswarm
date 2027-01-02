#!/usr/bin/env bash
# fcc-worker left: the branches whose work is not in the default branch, and what of origin may go. GitHub is a bare repository and a
# stub `gh`: no network, no model.
set -euo pipefail
bin=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d); trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/stub" "$tmp/home/.fcc/workers/.cloud" "$tmp/t"
export HOME=$tmp/home FCC_BIN_DIR=$bin FCC_LANG=en FCC_SESSION_ID=me LC_ALL=C.UTF-8 TMPDIR=$tmp/t FCC_STATUS_TTL=0 T=$tmp
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" PATH="$tmp/stub:$PATH"; unset FCC_HOME FCC_WORKER_DIR FREESWARM_BIN
hub=$tmp/hub.git repo=$tmp/repo
# The address is GitHub's, the place behind it is a folder here.
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n[url "%s"]\n insteadOf = https://github.com/o/r.git\n' "$hub" > "$tmp/gitconfig"
cat > "$tmp/stub/gh" <<'STUB'
#!/usr/bin/env python3
import json, os, sys
T, words = os.environ["T"], sys.argv[1:]
open(T + "/asked", "a").write(" ".join(w for w in words if not w.startswith("query=")) + "\n")
if os.path.exists(T + "/gh-fails"): sys.exit("gh: HTTP 502")
prs = [json.loads(l) for l in open(T + "/prs")]
if "graphql" in words:
    query = next(w for w in words if w.startswith("query="))
    if "states:[OPEN]" in query:
        prs = [p for p in prs if p["state"] == "OPEN"]
        if os.path.exists(T + "/meanwhile"): os.system(open(T + "/meanwhile").read())
    at = next((int(w[6:]) for w in words if w.startswith("after=")), 0)
    size = 2
    if at and os.path.exists(T + "/page-fails"): print('{"data":null,"errors":[{"message":"timeout"}]}'); sys.exit(1)
    print(json.dumps({"data": {"repository": {"defaultBranchRef": {"name": "main"}, "pullRequests": {"nodes": prs[at:at + size],
          "pageInfo": {"hasNextPage": at + size < len(prs), "endCursor": str(at + size)}}}}}))
else:
    print(json.dumps([{"name": l.strip()} for l in open(T + "/protected")]))
STUB
chmod +x "$tmp/stub/gh"; : > "$tmp/prs"; : > "$tmp/protected"; rc=0
fail() { echo "FAIL: $*; exit $rc: $(cat "$tmp/out")"; exit 1; }
left() { rc=0; "$bin/fcc-worker" left "$@" > "$tmp/out" 2>&1 || rc=$?; }
says() { grep -qF -- "$1" "$tmp/out"; }
# The state of a branch, or "done" when it is not listed.
state() {
  python3 -I -c 'import json,sys; print(" ".join(r["state"] for r in json.load(open(sys.argv[1]))["left"] if r["name"]==sys.argv[2]) or "done")' "$tmp/out" "$1"
}
is() { local s; left --json; [[ $rc == 0 ]] || fail "left --json"; s=$(state "$1"); [[ $s == "$2" ]] || fail "$1 is $s, not $2"; }   # BRANCH STATE
field() { python3 -I -c 'import json,sys; print(next(r for r in json.load(open(sys.argv[1]))["left"] if r["name"]==sys.argv[2])[sys.argv[3]])' "$tmp/out" "$1" "$2"; }
pr() {  # NUMBER STATE BRANCH SHA [BASE] [TITLE] [FORK]
  python3 -I -c 'import json,sys; n,s,b,h,base,title,fork=sys.argv[1:]; print(json.dumps(dict(number=int(n),state=s,title=title,url="https://github.com/o/r/pull/"+n,headRefName=b,headRefOid=h,baseRefName=base,isCrossRepository=bool(fork))))' \
    "$1" "$2" "$3" "$4" "${5:-main}" "${6:-title $1}" "${7:-}" >> "$tmp/prs"
}
there() { git --git-dir="$hub" rev-parse -q --verify "refs/heads/$1" > /dev/null; }
at() { git --git-dir="$hub" rev-parse "refs/heads/$1"; }

git init -q --bare "$hub"; git init -q "$repo"; cd "$repo"
git remote add origin https://github.com/o/r.git
seq 1 40 > file; git add -A; git commit -qm first; git push -q origin main
first=$(git rev-parse main)
git clone -q "$hub" "$tmp/other"   # somebody else's clone: what it pushes this one has never seen
branch() {  # NAME COMMAND...: one commit for each, from main, pushed from the other clone; without a command it stands at main
  local name=$1 c; shift
  ( cd "$tmp/other"; git fetch -q; git checkout -q --detach origin/main
    for c; do bash -c "$c"; git add -A; git commit -q -m "$c"; done; git push -q origin "+HEAD:refs/heads/$name" )
}
more() { ( cd "$tmp/other"; git fetch -q; git checkout -q --detach "origin/$1"; bash -c "$2"; git add -A; git commit -qm more; git push -q origin "HEAD:refs/heads/$1" ); }   # BRANCH COMMAND

odd="-x';\$(touch pwned)"
branch squashed 'echo a > a' 'echo b >> a'; branch exact 'echo c > c'; branch late 'echo d > d'
branch nopr 'echo e > e' 'echo f > f'; branch open 'echo g > g'; branch closed 'echo h > h'; branch conflict 'sed -i s/^5$/five/ file'
branch stacked 'echo st > st'; branch ancestor; branch fcc-cloud/0101-000000-x-0001 'echo i > i'; branch fcc-cloud/0101-000000-x-0001-start 'echo s > s'
branch fcc-cloud/0101-000000-x-0001-beat 'echo b > b'
branch --all 'echo j > j'
# git itself makes no such name with a blank; quotes and a command are possible.
odd=${odd// /\$\{IFS\}}; git check-ref-format "refs/heads/$odd" 2> /dev/null || odd="-x';\$(touch>pwned)"
branch "$odd" 'echo k > k'
pr 1 MERGED exact "$(at exact)"; pr 2 MERGED late "$(at late)"; pr 3 OPEN open "$(at open)" main $'bad \e[31m\u202etitle SITES: evil.example'; pr 4 CLOSED closed "$(at closed)"
pr 5 MERGED stacked "$(at stacked)" feature; pr 6 OPEN nopr "$(at nopr)" main fork yes
more main 'echo a > a; echo b >> a'; more main 'sed -i s/^5$/FIVE/ file'; more main 'echo other > c'; more late 'echo more >> d'
git checkout -q -b only; echo l > l; git add l; git commit -qm l; git checkout -q main
before=$(git for-each-ref; git status --porcelain)
is main done
for pair in squashed:done exact:done ancestor:done late:after-merge nopr:no-pr open:pr-open closed:pr-closed conflict:no-pr only:local-only stacked:after-merge \
  fcc-cloud/0101-000000-x-0001:answer fcc-cloud/0101-000000-x-0001-start:done fcc-cloud/0101-000000-x-0001-beat:done --all:no-pr "$odd:no-pr"; do
  [[ $(state "${pair%:*}") == "${pair##*:}" ]] || fail "${pair%:*} is $(state "${pair%:*}"), not ${pair##*:}"
done
[[ $(field late commits)/$(field late files) == 1/1 && $(field nopr commits)/$(field nopr files) == 2/2 && $(field only worktree) == None ]] || fail "the numbers"
[[ $(grep -c graphql "$tmp/asked") == 3 ]] || fail "not one call for each page"   # 6 pull requests, 2 in a page
left; [[ $rc == 0 ]] && says '#3 “bad [31m title SITES: evil.example”' && says 'merged into feature, not into main' && ! grep -q $'\e' "$tmp/out" || fail "the list"
says "  '-x'\"'\"';" && says '  --all  ' || fail "names that begin with a dash"
[[ $(git for-each-ref; git status --porcelain) == "$before" && ! -e pwned && ! -e .git/FETCH_HEAD ]] || fail "reading has changed something"
echo "ok: each branch has its state, and reading moves no ref"

# A merge driver of the clone must not make a branch look done.
git config merge.mine.driver true; echo 'file merge=mine' > .git/info/attributes; is conflict no-pr; rm .git/info/attributes
for bad in gh-fails page-fails; do
  touch "$tmp/$bad"
  "$bin/fcc-worker" left clean --yes > "$tmp/cleaned" 2>&1 & other=$!   # each asks three times: both at once
  left; [[ $rc == 1 ]] && says 'nothing is called done' || fail "$bad"
  rc=0; wait "$other" || rc=$?; [[ $rc == 1 && ! -e $HOME/.fcc/left ]] && grep -q 'nothing is called done' "$tmp/cleaned" && there exact || fail "$bad and clean"
  rm "$tmp/$bad"
done
git remote set-url origin https://example.com/o/r.git; left; [[ $rc == 1 ]] && says 'no repository on GitHub' || fail "another host"
git remote set-url origin https://github.com/o/r.git
echo "ok: without an answer nothing is done"

# ── a local branch and its own on origin ──
git fetch -q; git checkout -q -b nopr origin/nopr; echo z > z; git add z; git commit -qm z; git checkout -q main
is nopr no-pr; [[ $(field nopr unpushed) == 1 && $(field nopr commits) == 3 ]] || fail "not pushed"
left finish nopr; [[ $rc == 1 ]] && says 'git push first' || fail "finish of what is not pushed"
git branch -q -D nopr; git branch -q renamed origin/nopr; is renamed done; git branch -q -D renamed
git branch -q old origin/exact; is old done; git branch -q -D old
git merge -q --ff-only origin/main; echo m > m; git add m; git commit -qm m; is main local-only; git reset -q --hard origin/main
echo "ok: what is only here is told apart from what is on origin too"

# ── given up ──
left drop nopr; [[ $rc == 2 ]] || fail "drop without a reason"
left drop nothing why; [[ $rc == 1 ]] || fail "drop of nothing"
left drop nopr $'no longer\e[1m needed'; [[ $rc == 0 ]] || fail "drop"
is nopr done; left --all; says 'given up: no longer [1m needed' && there nopr || fail "left --all"
more nopr 'echo n > n'
is nopr no-pr; left drop nopr again; is nopr done; left undrop nopr; is nopr no-pr; left undrop nopr; [[ $rc == 1 ]] || fail "undrop twice"
for name in "$odd" --all; do left drop "$name" odd; [[ $rc == 0 ]] || fail "drop of $name"; is "$name" done; done
echo "ok: a tip that was given up stays away until it moves"

# ── clean ──
for name in wt up safe production base moved fcc-cloud/0101-000000-y-0002 "-q'"; do branch "$name"; done
old=$(GIT_COMMITTER_DATE='2020-01-01T00:00Z' git commit-tree -p "$first" -m old "$first^{tree}"); git push -q origin "$old:refs/heads/fcc-cloud/0101-000000-o-0004" "$old:refs/heads/fcc-cloud/0101-000000-z-0003"
mkdir -p "$HOME/.fcc/workers/.cloud/0101-000000-z-0003"; echo session=x > "$HOME/.fcc/workers/.cloud/0101-000000-z-0003/job"
git fetch -q; git worktree add -q -b wt "$tmp/wt" origin/wt > /dev/null; git worktree add -q -b mine "$tmp/up" origin/up > /dev/null
echo safe > "$tmp/protected"; pr 7 OPEN topic "$(at nopr)" base
all=$(git --git-dir="$hub" for-each-ref); mine=$(git for-each-ref refs/heads; git worktree list)
left clean; [[ $rc == 0 && $(git --git-dir="$hub" for-each-ref) == "$all" ]] && says 'can be deleted on origin: 6' && [[ $(grep -c '^  [^ ]*$' "$tmp/out") == 6 ]] || fail "clean without --yes"
says '1 (open pull request)' && says '1 (protected)' && says '2 (worktree)' && says '1 (branch people deploy' && says '1 (cloud job younger' && says '1 (cloud job of this' || fail "what stays"
sha=$(at exact) was=$(at moved)
# Between the test and the deletion somebody pushes to one of them: in the last question to GitHub.
new=$(git commit-tree -p "$was" -m new "$was^{tree}"); git push -q origin "$new:refs/heads/spare"; git push -q origin :refs/heads/spare
echo "git --git-dir='$hub' update-ref refs/heads/moved $new" > "$tmp/meanwhile"
left clean --yes; rm "$tmp/meanwhile"
[[ $rc == 1 && $(at moved) == "$new" ]] && says 'moved: [rejected] (stale info)' && says 'deleted on origin: 5' || fail "a tip that moved"
for b in squashed exact ancestor "-q'" fcc-cloud/0101-000000-o-0004; do ! there "$b" || fail "$b is still there"; done
for b in main wt up safe production base late nopr open closed conflict stacked "$odd" --all fcc-cloud/0101-000000-{x-0001,x-0001-start,y-0002,z-0003}; do
  there "$b" || fail "$b is gone"
done
[[ $(git for-each-ref refs/heads; git worktree list) == "$mine" && ! -e pwned ]] || fail "something of this computer went"
record=$(echo "$HOME"/.fcc/left/deleted-o.r-*.tsv); grep -qxF "exact	$sha" "$record" || fail "the record"
git push -q origin "$sha:refs/heads/exact"; there exact || fail "it does not come back"
echo "ok: only what is done, free and unmoved goes from origin, and it can come back"

# More than one group: one that fails is told and the others go on. The record is there before the first push.
for i in $(seq 100 160); do echo "create refs/heads/many-$i $was"; done | git --git-dir="$hub" update-ref --stdin
printf '#!/bin/sh\ngrep -q many-160 "%s" || exit 1\n! grep -q many-120\n' "$record" > .git/hooks/pre-push; chmod +x .git/hooks/pre-push
left clean --yes; [[ $rc == 1 ]] && says 'group 1: 50 branches were not deleted' && there many-120 && ! there many-160 || fail "groups"
rm .git/hooks/pre-push; left clean --yes; [[ $rc == 0 ]] && ! there many-120 || fail "the second time"
branch again; git config remote.origin.pushurl https://github.com/o/fork.git; left clean --yes; [[ $rc == 1 ]] && there again || fail "pushed to another place"
git config --unset remote.origin.pushurl
echo "ok: groups, and a hook that says no"

# ── finish: what it hands to swarm ──
mkdir "$tmp/bin"; cp "$bin/fcc-left" "$tmp/bin/"
cat > "$tmp/bin/fcc-worker" <<'STUB'
#!/usr/bin/env bash
echo "$*" > "$T/swarm"; echo "${FCC_AFTER_SWARM:-}" > "$T/after"; git config core.hooksPath >> "$T/after"; cat "${@: -1}" > "$T/rows"
while IFS='|' read -r _ _ dir _ task; do git -C "${dir// /}" rev-parse HEAD >> "$T/heads"; cat "${task# @}" >> "$T/briefs"; done < "$T/rows"
exit "$(cat "$T/swarm-rc" 2> /dev/null || echo 0)"
STUB
chmod +x "$tmp/bin/fcc-worker"
finish() { rc=0; python3 -I "$tmp/bin/fcc-left" finish "$@" > "$tmp/out" 2>&1 || rc=$?; }
finish only; [[ $rc == 1 ]] || fail "finish of a local one"
finish exact; [[ $rc == 1 ]] || fail "finish of a done one"
finish 1 2 3 4 5 6; [[ $rc == 2 ]] || fail "six at once"
git worktree add -q --detach "$tmp/away" main > /dev/null; mv "$tmp/away" "$tmp/unplugged"   # as on a disk that is not there now
mkdir -p "$HOME/.fcc/workers/.cloud/0101-000000-x-0001"; echo session=x > "$HOME/.fcc/workers/.cloud/0101-000000-x-0001/job"
finish fcc-cloud/0101-000000-x-0001; [[ $rc == 1 && ! -e $tmp/swarm ]] && says 'still at work' || fail "finish of a job that runs"
finish late only; [[ $rc == 1 && ! -e $tmp/swarm ]] || fail "one of two started"
git config core.hooksPath .githooks   # a folder that the branch itself would bring
finish late open; [[ $rc == 0 && $(cat "$tmp/heads") == "$(at late)"$'\n'"$(at open)" && $(grep -c '^cloud:sonnet | left-[12]-[a-z]* | [^|]* | write | @/' "$tmp/rows") == 2 ]] || fail "finish"
grep -q '"branch": "late"' "$tmp/briefs" && grep -q 'NEVER: merge, close' "$tmp/briefs" && ! grep -q $'\e' "$tmp/briefs" && ! grep -q SITES: "$tmp/briefs" && says 'FETCH_HEAD:refs/heads/late' || fail "the brief"
[[ $(cat "$tmp/after") == $'0\n/dev/null' && $(grep -cx 'PLACE: cloud' "$tmp/briefs") == 2 ]] || fail "something of the branch could run here"
rm "$tmp/swarm"; finish late; [[ $rc == 1 && ! -e $tmp/swarm ]] && says 'not long ago' || fail "a second worker for one tip"
touch -d '7 hours ago' .git/fcc-left/finish-*; git config --unset core.hooksPath
echo 1 > "$tmp/swarm-rc"; finish late; [[ $rc == 1 && -e $tmp/swarm ]] || fail "swarm said no"
rm "$tmp/swarm"; finish late; [[ -e $tmp/swarm ]] || fail "a start that failed blocks the next one"
[[ $(git worktree list | wc -l) == 4 && -z $(ls .git/fcc-left | grep start-) ]] || fail "a start folder is left"
mv "$tmp/unplugged" "$tmp/away"; git -C "$tmp/away" rev-parse -q --verify HEAD > /dev/null || fail "a worktree that was away is forgotten"
git worktree remove --force "$tmp/away"; rm -r "$HOME/.fcc/workers/.cloud/0101-000000-x-0001"
echo "ok: finish starts from the very tip, and leaves no folder"

# ── sort: one group for each row, with its proof ──
job() {  # BRANCH TASK [STATE]: a cloud job of this computer; without STATE it is over
  local d=$HOME/.fcc/workers/.cloud/${1#fcc-cloud/}
  mkdir -p "$d"; echo session=x > "$d/job"; echo "$2" > "$d/task"; [[ ${3:-} == runs ]] || echo done > "$d/state"
}
on() { ( cd "$tmp/other"; git fetch -q; git checkout -q --detach "origin/$1"; bash -c "$3"; git add -A; git commit -qm "$3"; git push -q origin "HEAD:refs/heads/$2" ); }   # FROM NEW COMMAND
empty() {  # BRANCH MESSAGE DATE: a commit without a file, as a machine's door makes
  local sha; sha=$(GIT_COMMITTER_DATE=$3 git commit-tree -m "$2" "$(git mktree < /dev/null)"); git push -q origin "$sha:refs/heads/$1"
}
group() { python3 -I -c 'import json,sys; print(" ".join(g for g,rows in json.load(open(sys.argv[1]))["groups"].items() for r in rows if r["name"]==sys.argv[2]) or "none")' "$tmp/out" "$1"; }
groups() { local p; for p; do [[ $(group "${p%:*}") == "${p##*:}" ]] || fail "${p%:*} is $(group "${p%:*}"), not ${p##*:}"; done; }
git fetch -q; git merge -q --ff-only origin/main
branch s-squash 'echo one > sq'; branch s-back 'echo back > back'; branch s-inside 'echo p > inside'
on s-inside s-whole 'echo q > inside'
branch s-low 'echo st1 > stack'; on s-low s-high 'echo st2 >> stack'
GIT_COMMITTER_DATE=2020-01-03T00:00Z branch s-small 'echo same > same  # small'; branch s-big 'echo same > same' 'echo extra > extra'
branch s-later 'echo w > waits'
GIT_COMMITTER_DATE=2020-01-01T00:00Z branch fcc-cloud/0102-000000-t-0001 'echo try1 > tried'; branch fcc-cloud/0102-000000-t-0002 'echo try2 > tried'
branch fcc-cloud/0102-000000-r-0003 'echo runs > runs'
job fcc-cloud/0102-000000-t-0001 "one task"; job fcc-cloud/0102-000000-t-0002 "one task"; job fcc-cloud/0102-000000-r-0003 other runs
empty fcc-cloud/0102-000000-d-0004 'FCC-CLOUD 0102-000000-d-0004 open' 2020-01-01T00:00Z
empty fcc-cloud/0102-000000-y-0005 'FCC-CLOUD 0102-000000-y-0005 open' "$(date -u +%Y-%m-%dT%H:%MZ)"
pr 8 MERGED s-whole "$(at s-whole)"
more main 'echo one > sq'; more main 'echo back > back'   # a squash brought each in
squash=$(at main)
more main 'echo two >> sq'                           # and the default branch went on
git fetch -q; git checkout -q --detach origin/main; git rm -q back; git commit -qm "Revert it" -m "This reverts commit $squash."; git push -q origin HEAD:main; git checkout -q main
before=$(git --git-dir="$hub" for-each-ref; git for-each-ref refs/heads; cat "$HOME"/.fcc/workers/.cloud/*/job)
left sort --json; [[ $rc == 0 ]] || fail "left sort"
groups s-squash:in s-inside:in s-low:outdated s-high:decide s-small:outdated s-big:decide s-later:decide s-back:decide conflict:unknown \
  only:decide open:decide fcc-cloud/0102-000000-t-0001:outdated fcc-cloud/0102-000000-t-0002:decide fcc-cloud/0102-000000-r-0003:unknown \
  fcc-cloud/0102-000000-d-0004:outdated fcc-cloud/0102-000000-y-0005:unknown
says 'the merged #8 holds this commit' && says 'all its commits are in s-high' && says 'same in s-big' && says 'later try of the same task' || fail "the evidence"
[[ $(git --git-dir="$hub" for-each-ref; git for-each-ref refs/heads; cat "$HOME"/.fcc/workers/.cloud/*/job) == "$before" ]] || fail "sort has changed something"
cp "$tmp/out" "$tmp/first"; left sort --json; [[ $rc == 0 ]] || fail "sort again"
python3 -I -c 'import json,sys; a,b=(json.load(open(p))["groups"] for p in sys.argv[1:]); sys.exit(a!=b)' "$tmp/first" "$tmp/out" || fail "the cache changes the answer"
echo "ok: sort names a group and the proof of it, and changes nothing"
more main 'echo w > waits'; more main 'echo more >> waits'   # what was kept of s-later is about an older default branch
left sort --json; groups s-later:in s-big:decide
count() { head -n 1 .git/fcc-left/sorted | cut -d' ' -f2; }
n=$(count); left drop s-big "not wanted"; [[ $rc == 0 && $(count) == $((n - 1)) ]] || fail "one less needs a decision"
left sort; [[ $rc == 0 ]] && says 'needs a decision' && says 'fcc-worker left finish' && ! says 'clean --yes' || fail "the list of sort"
left sort --yes; [[ $rc == 2 ]] || fail "sort takes no --yes"
rm -r "$HOME"/.fcc/workers/.cloud/0102-*
echo '{"version":3,"prs":[],"has":null}' > .git/fcc-left/sort.json; left sort --json; [[ $rc == 0 ]] || fail "a broken cache"
branch s-side 'echo v1 > side' 'echo v2 > side'; ( cd "$tmp/other"; git fetch -q; git checkout -q --detach origin/main; git merge -q --no-ff -m "a merge" origin/s-side; git push -q origin HEAD:main )
( cd "$tmp/other"; git checkout -q --detach origin/main~1; echo v1 > side; git add -A; git commit -qm stale; git push -q origin +HEAD:refs/heads/s-stale )
branch s-work 'echo w1 > work'; on s-work s-undo 'rm work'
branch s-only 'echo o > only-here'; on s-only s-took 'rm only-here; echo t > other-thing'   # the newer one took the work back
branch s-first 'echo f1 > stacked'; on s-first s-second 'echo f2 >> stacked'; pr 9 OPEN s-first "$(at s-first)"
branch s-half 'echo h1 > half1; echo h2 > half2'; more main 'echo h1 > half1'; half=$(at main); more main 'echo h2 > half2'   # came in with two commits, and one was taken back
( cd "$tmp/other"; git fetch -q; git checkout -q --detach origin/main; git rm -q half1; git commit -qm "Revert it" -m "This reverts commit $half."; git push -q origin HEAD:main )
left sort --json; groups s-stale:unknown s-work:decide s-undo:none s-only:decide s-took:decide s-first:decide s-half:decide
more main 'echo z > z'; left sort --json   # keeps that s-undo changes nothing
( cd "$tmp/other"; git fetch -q; git checkout -q --detach origin/main; git merge -q --no-ff -m "takes s-work" origin/s-work; git push -q origin HEAD:main )
left sort --json; groups s-work:none s-undo:decide
echo "ok: a state that only a merged side branch had, or a branch that took the work back, is no proof"
echo "ok: a kept answer does not outlive a change of the same file"

# ── clean --sorted ──
for n in s-in:1 s-in-wt:2 s-in-pr:3 fcc-cloud/0102-000000-k-0006:5; do GIT_COMMITTER_DATE=2020-01-05T00:00Z branch "${n%:*}" "echo in > in${n#*:}"; done; branch s-in-young 'echo in > in4'
job fcc-cloud/0102-000000-k-0006 kept; GIT_COMMITTER_DATE=2020-01-05T00:00Z branch s-old-low 'echo l1 > ladder'; on s-old-low s-old-top 'echo l2 >> ladder'
more main 'for n in 1 2 3 4 5; do echo in > in$n; done'; more main 'for n in 1 2 3 4 5; do echo on >> in$n; done'
pr 10 OPEN s-in-pr "$(at s-in-pr)"; git fetch -q; git branch -q s-in origin/s-in; git worktree add -q -b s-in-wt "$tmp/keep" origin/s-in-wt; gone=$(at s-in)
left clean --sorted; [[ $rc == 0 ]] && says '  s-in  ' && says '  s-old-low  ' && ! says '  s-old-top  ' && ! says k-0006 && ! says s-in-wt && ! says s-in-pr && ! says s-in-young && ! says s-first && there s-in || fail "the list of clean --sorted"
left clean --sorted --days 0; [[ $rc == 2 ]] || fail "days"
git update-ref refs/fcc-left/deleted/2020-01-01/x main
left clean --sorted --yes; [[ $rc == 0 ]] && ! there s-in && ! there s-old-low && ! git rev-parse -q --verify refs/heads/s-in > /dev/null || fail "clean --sorted --yes"
there s-old-top && there fcc-cloud/0102-000000-k-0006 && there s-in-wt && there s-in-pr && there s-in-young && there s-first && there s-only && git rev-parse -q --verify refs/heads/s-in-wt > /dev/null || fail "it took too much"
[[ $(git rev-parse "refs/fcc-left/deleted/$(date +%F)/$gone") == "$gone" ]] && ! git rev-parse -q --verify refs/fcc-left/deleted/2020-01-01/x > /dev/null || fail "what was deleted is kept for a while"
# An outdated one goes only while what it is in says something itself.
python3 -I - "$bin/fcc-left" << 'EOF' || fail "what an outdated one is in"
import importlib.machinery, importlib.util, sys, types
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("left", sys.argv[1]); left = importlib.util.module_from_spec(importlib.util.spec_from_loader("left", loader)); loader.exec_module(left)
row = lambda name, group, **more: {"name": name, "tip": name, "group": group, "committed": 0, "state": "no-pr", **more}
rows = [row("a", "outdated", by=["b", "b"]), row("b", "outdated", by=["c", "c"]), row("c", "decide"), row("d", "outdated", by=["e", "e"]), row("e", "outdated"),
        row("f", "outdated", by=["g", "g"], on_origin=True), row("g", "decide", on_origin=False), row("h", "outdated", by=["i", "i"], on_origin=True), row("i", "decide", on_origin=True)]
got = [r["name"] for r in left.sorted_out(types.SimpleNamespace(upstream={}, default="main"), rows, 2, set(), [], [])]
sys.exit(got != ["a", "b", "e", "h"])   # g is only on this computer
EOF
git worktree remove --force "$tmp/keep"; rm -r "$HOME/.fcc/workers/.cloud/0102-000000-k-0006"; git branch -q -D s-in-wt
echo "ok: clean --sorted deletes what is in and old, nothing in use, and it can come back"

# ── status ──
export FCC_WORKER_DIR=$tmp/jobs; mkdir "$tmp/jobs"   # not the usual folder: nothing is asked in the background
status() { rc=0; (cd "$1" && "$bin/fcc-worker" status) > "$tmp/out" 2>&1 || rc=$?; [[ $rc == 0 ]] || fail status; }
rm -f .git/fcc-left/sorted
for c in s-small s-in-wt s-in-pr fcc-cloud/0102-000000-k-0006 fcc-cloud/0102-000000-t-0001 fcc-cloud/0102-000000-d-0004; do git push -q origin --delete "$c" 2> /dev/null || true; done   # years old
cache=.git/fcc-left/status now=$(date +%s)
left; : > "$tmp/asked"
status "$repo"; grep -qE '^left: [0-9]+ works not merged \(oldest 0 hours\): fcc-worker left$' "$tmp/out" || fail "the line"
status "$tmp/wt"; says 'left: ' || fail "in a worktree"; mkdir -p sub/dir; status sub/dir; says 'left: ' || fail "in a folder of it"
echo "$now 1 $((now - 3 * 86400 - 60)) $now" > "$cache"; status "$repo"; says 'left: 1 work not merged (oldest 3 days)' || fail "the age"
echo "$now 7 $now $now" > "$cache"; echo "$now 2" > .git/fcc-left/sorted; status "$repo"; says 'left: 2 works need a decision (7 not merged): fcc-worker left sort' || fail "the line after sort"
for c in "$((now - 700000)) 2" 'x[$(touch pwned)] 1' ''; do echo "$c" > .git/fcc-left/sorted; status "$repo"; says 'left: 7 works not merged' || fail "the old line for '$c'"; done; rm .git/fcc-left/sorted
echo "$now 1 $((now - 3 * 86400 - 60)) $now" > "$cache"
FCC_LANG=hu status "$repo"; says '3 napos' || fail "in Hungarian"
for c in "$now 0 0 $now" "$((now - 3700)) 4 $now $now" 'x[$(touch pwned)] 1 1 1' ''; do echo "$c" > "$cache"; status "$repo"; ! says 'left: ' || fail "a line for '$c'"; done
status "$tmp"; ! says 'left: ' || fail "outside a repository"
[[ ! -s $tmp/asked && ! -e pwned ]] || fail "status asked GitHub"
# In the usual folder an old answer is made new behind it, once. One that fails is not asked for again at once.
unset FCC_WORKER_DIR; rm -f "$cache"; status "$repo"; ! says 'left: ' || fail "it waited"
for _ in $(seq 100); do [[ $(cat "$cache" 2> /dev/null) != [1-9]* ]] || break; sleep .1; done
: > "$tmp/asked"; status "$repo"; says 'left: ' && sleep 1 && [[ ! -s $tmp/asked ]] || fail "the new answer"
touch "$tmp/gh-fails"; rm "$cache"; "$bin/fcc-left" _refresh > /dev/null 2>&1 || true; : > "$tmp/asked"
status "$repo"; sleep 1; [[ $(cat "$cache") == "0 0 0 "* && ! -s $tmp/asked ]] || fail "asked again at once"
[[ -z $(ls -A "$TMPDIR") ]] || fail "something is left in the temporary folder"
echo "ok: status has one line from the last answer, and never waits"
