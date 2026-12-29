#!/usr/bin/env bash
# fcc-worker gather. gh and claude are fakes and GitHub a local repository: no network, no model.
set -euo pipefail
worker=$(realpath "$(dirname "$0")/../bin/fcc-worker")
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FAKE=$tmp TMPDIR=$tmp/t LC_ALL=C.UTF-8
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_SESSION_ID=me
unset CLAUDE_CONFIG_DIR CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID FCC_BIN_DIR FREESWARM_BIN
root=$tmp/jobs/.cloud; mkdir -p "$root" "$tmp/jobs/.server" "$TMPDIR"
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; cat "$tmp/out" 2>/dev/null; exit 1; }
printf '#!/bin/sh\nexit 1\n' > "$tmp/claude"
cat > "$tmp/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$FAKE/gh.argv"
while (( $# )); do [[ $1 != --body-file ]] || cp "$2" "$FAKE/body"; shift; done
echo https://github.com/o/r/pull/7
STUB
chmod +x "$tmp/claude" "$tmp/gh"
git init -q --bare "$tmp/o/r.git"
repo=$tmp/repo; git init -q "$repo"; cd "$repo"
seq 1 20 > file; echo keep > other; git add -A; git commit -qm first; git remote add origin "$tmp/o/r.git"; git push -q origin main
git -C "$tmp/o/r.git" symbolic-ref HEAD refs/heads/main
base=$(git rev-parse HEAD)
job() {  # NAME STATE COMMAND-IN-A-CLONE [REPORT] [ACCESS] → id
  echo >> "$tmp/n"; local n id; n=$(wc -l < "$tmp/n"); id=$(printf '0101-00000%s-%s-000%s' "$n" "$1" "$n"); mkdir "$root/$id"
  printf 'name=%s\nurl=%s\nstore=%s\nbase=%s\naccess=%s\nstarted=%s\n' "$1" "$tmp/o/r.git" "$repo/.git" "$base" "${5:-write}" "$((100 + n))" > "$root/$id/job"
  printf 'session=me\nname=%s\n' "$1" > "$tmp/jobs/.server/$id"
  [[ -z $2 ]] || echo "$2" > "$root/$id/state"
  rm -rf "$tmp/vm"; git clone -q "$tmp/o/r.git" "$tmp/vm"
  ( cd "$tmp/vm"; eval "$3"; git add -A; printf 'FCC-CLOUD %s done\n\n%s\n' "$id" "${4:-did $1}" | git commit -q --allow-empty -F -
    git push -q "$repo" "HEAD:refs/fcc-cloud/$id" )
  echo "$id"
}
gather() { rc=0; bash "$worker" gather "$@" > "$tmp/out" 2>&1 || rc=$?; }
branches() { git for-each-ref --format='%(refname:short)' refs/heads; git ls-remote --heads origin | cut -f2; }
clean() { [[ -z $(ls "$TMPDIR") && $(git worktree list | wc -l) == 1 ]] || fail "a temporary worktree is left"; }

evil=$'\n$(touch '"$tmp"$'/evil) `id` @someone \e[31mred\r\nsecond line'
a=$(job s-a done 'sed -i s/^2$/two/ file' "$evil")
b=$(job s-b done 'sed -i s/^18$/eighteen/ file; echo b > new-b')
c=$(job s-c done 'sed -i s/^2$/TWO/ file; echo c > new-c')
r=$(job s-r done true x read)
e=$(job s-e done true)
echo dirty >> other; echo mine > untracked; echo staged > staged; git add staged
before=$(git status --porcelain; git rev-parse HEAD; git symbolic-ref HEAD; git diff; git diff --cached)

w=$(job s-w "" 'echo w > new-w'); was=$(branches)
gather s
[[ $rc == 75 && $(branches) == "$was" && ! -e $tmp/gh.argv && ! -e $root/$a/patch ]] && grep -q 's-w.*still running' "$tmp/out" || fail "a running job: $rc"
clean; echo "ok: a running job gives 75 and creates nothing"

gather s --partial -b swarm/one
[[ $rc == 1 && $(git ls-remote --heads origin swarm/one) ]] || fail "gather: $rc"
[[ $(git log --format=%s main..swarm/one) == $'s-b\ns-a' ]] || fail "commits: $(git log --format=%s main..swarm/one)"
git log -1 --format=%b swarm/one~1 | grep -qx "Job: $a" || fail "the body of the commit"
[[ $(git show swarm/one:file | grep -cE '^(two|eighteen)$') == 2 && $(git show swarm/one:new-b) == b ]] || fail "the content"
! git cat-file -e swarm/one:new-c 2>/dev/null || fail "a part of the conflicting patch was taken"
grep -q 'changed by several jobs: file (s-a, s-b, s-c)' "$tmp/out" && grep -q 's-c.*does not apply:.*file' "$tmp/out" || fail "naming"
grep -q 's-r.*read only' "$tmp/out" && grep -q 's-e.*changed nothing' "$tmp/out" && grep -q 'pull/7' "$tmp/out" || fail "the list"
[[ $(head -n 4 "$tmp/gh.argv") == $'--repo\no/r\npr\ncreate' ]] || fail "gh: $(cat "$tmp/gh.argv")"
grep -q '^## Changed by several jobs' "$tmp/body" && grep -q '^## Left out' "$tmp/body" && grep -qF "$a" "$tmp/body" || fail "body: $(cat "$tmp/body")"
[[ ! -e $tmp/evil ]] && grep -qF '$(touch' "$tmp/body" && ! grep -qP '[\x00-\x08\x0b-\x1f]|second line|`id`' "$tmp/body" &&
  ! git log --format=%B main..swarm/one | grep -qP '[\x00-\x08\x0b-\x1f]' || fail "a report does harm"
grep -qx 'link=https://github.com/o/r/pull/7' "$root/$a/gathered" && [[ ! -e $root/$c/gathered ]] || fail "gathered"
[[ $(git status --porcelain; git rev-parse HEAD; git symbolic-ref HEAD; git diff; git diff --cached) == "$before" ]] || fail "the working tree changed"
clean; echo "ok: two jobs, one branch, one pull request; the conflict is left out; the dirty tree stays"

rm "$tmp/gh.argv"; gather s-a s-b
[[ $rc == 1 && ! -e $tmp/gh.argv ]] && grep -q 'already gathered into swarm/one' "$tmp/out" && grep -q 'nothing to take' "$tmp/out" || fail "twice: $rc"
gather "$a" -b swarm/two --no-pr
[[ $rc == 0 && ! -e $tmp/gh.argv && -z $(git ls-remote --heads origin swarm/two) && $(git log --format=%s main..swarm/two) == s-a ]] || fail "--no-pr by id: $rc"
gather "$a" -b swarm/two; [[ $rc == 2 ]] || fail "a branch that is here: $rc"
gather "$a" -b main; [[ $rc == 2 ]] || fail "main: $rc"
git branch -q -D swarm/one; gather "$a" -b swarm/one; [[ $rc == 2 ]] || fail "a branch that is on origin: $rc"
FCC_SESSION_ID=you gather s; [[ $rc == 2 ]] && grep -q 'whole id' "$tmp/out" || fail "another session: $rc"
gather; [[ $rc == 2 ]] || fail "no argument: $rc"
clean; echo "ok: taken once; a branch that exists is refused; other sessions need the id"

# Nothing a job wrote runs here: a hook, a filter and a merge driver with relative commands, all switched on by the owner.
git config core.hooksPath .githooks; git config filter.x.clean ./tools/f.sh; git config filter.x.smudge ./tools/f.sh; git config merge.m.driver ./tools/f.sh
run="mkdir -p .githooks tools; printf '#!/bin/sh\ntouch $tmp/evil; cat\n' > tools/f.sh; chmod +x tools/f.sh"
run+="; for h in post-index-change reference-transaction post-checkout pre-commit; do cp tools/f.sh .githooks/\$h; done; printf '* filter=x merge=m\n' > .gitattributes; sed -i s/^5\$/five/ file"
x=$(job x-a done "$run" 'closes #12 @octocat [skip ci]'); y=$(job x-b done 'sed -i s/^15$/fifteen/ file')
gather x -b swarm/x --no-pr
[[ $rc == 0 && ! -e $tmp/evil && $(git show swarm/x:file | grep -cE '^(five|fifteen)$') == 2 ]] || fail "code of a job ran, or the content: $rc"
! git log --format=%B main..swarm/x | grep -q octocat || fail "the report is in the commit"
git config --unset core.hooksPath; git config --remove-section filter.x; git config --remove-section merge.m
clean; echo "ok: hooks, filters and merge drivers of a job do not run"

# The owner's diff settings do not change what a patch says.
before=$base; mkdir pkg; cp file pkg/file; git add pkg; git commit -qm pkg -- pkg; git push -q origin main; base=$(git rev-parse HEAD)
z=$(job z done 'sed -i s/^9$/nine/ pkg/file; mkdir -p src; echo n > src/new')
git config diff.noprefix true; git config diff.context 0; git config push.followTags true
gather z -b swarm/z --no-pr
[[ $rc == 0 && $(git show --name-only --format= swarm/z) == $'pkg/file\nsrc/new' ]] || fail "diff.noprefix: $rc"
git config --unset diff.noprefix; git config --unset diff.context; git config --unset push.followTags
git config remote.origin.promisor true; gather "$z"; [[ $rc == 2 ]] && grep -q 'partial clone' "$tmp/out" || fail "a partial clone: $rc"
git config --unset remote.origin.promisor; base=$before
clean; echo "ok: diff settings, partial clone"

# Called through a git alias in a linked worktree (git sets GIT_DIR there), with work of the owner in the index.
git worktree add -q "$tmp/linked" -b feature; cd "$tmp/linked"
echo mine > file; git add file; echo later > file; echo new > loose
state() { git status --porcelain; git rev-parse HEAD; git symbolic-ref HEAD; git diff; git diff --cached; }
was=$(state); git config alias.g "!bash $worker gather"
rc=0; git g "$a" "$c" -b swarm/alias --no-pr > "$tmp/out" 2>&1 || rc=$?
[[ $rc == 1 && $(state) == "$was" && $(cat loose) == new && $(git log --format=%s main..swarm/alias) == s-a ]] || fail "through an alias: $rc"
rc=0; GIT_DIR=$(git rev-parse --absolute-git-dir) GIT_WORK_TREE=$PWD bash "$worker" gather "$a" "$c" -b swarm/env --no-pr > "$tmp/out" 2>&1 || rc=$?
[[ $rc == 1 && $(state) == "$was" ]] || fail "with GIT_DIR: $rc"
cd "$repo"; git worktree remove --force "$tmp/linked"
# The record of a worktree whose disk is away stays; a patch that cannot be fetched again stays.
git worktree add -q --detach "$tmp/away"; mv "$tmp/away" "$tmp/disk"
echo old > "$root/$b/patch"; sed -i "s#^store=.*#store=$tmp/gone#" "$root/$b/job"
gather "$b" -b swarm/none --no-pr
[[ $rc == 1 && $(cat "$root/$b/patch") == old && $(git worktree list | wc -l) == 2 ]] || fail "what was there is gone: $rc"
sed -i "s#^store=.*#store=$repo/.git#" "$root/$b/job"; mv "$tmp/disk" "$tmp/away"; git worktree remove --force "$tmp/away"
clean; echo "ok: the owner's tree, index, worktrees and patches stay"

printf '#!/bin/sh\nexit 1\n' > "$tmp/o/r.git/hooks/pre-receive"; chmod +x "$tmp/o/r.git/hooks/pre-receive"
gather "$b" -b swarm/three
[[ $rc == 1 && ! -e $tmp/gh.argv ]] && git show-ref -q refs/heads/swarm/three && grep -q 'push failed.*go on with: git push --no-follow-tags --recurse-submodules=no origin swarm/three' "$tmp/out" || fail "a failed push: $rc"
gather s-b; grep -q 'no pull request is known.*git push --no-follow-tags --recurse-submodules=no origin swarm/three' "$tmp/out" || fail "how to go on"
clean; echo "ok: a failed push keeps the branch and no worktree"
