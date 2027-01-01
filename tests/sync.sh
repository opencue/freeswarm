#!/usr/bin/env bash
# fcc-worker sync: one git fetch for all windows. GitHub is a local repository and git is counted: no network.
set -euo pipefail
bin=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d); trap 'rm -rf -- "$tmp"' EXIT
export HOME=$tmp FCC_HOME=$tmp/fcc FCC_LANG=en GIT_CONFIG_GLOBAL="$tmp/gitconfig" FAKE=$tmp
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR CLAUDE_CONFIG_DIR
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; exit 1; }
real=$(command -v git)
mkdir "$tmp/path"
# Counts the fetches; holds one while there is a file hold.
cat > "$tmp/path/git" <<STUB
#!/usr/bin/env bash
if [[ " \$* " == *" fetch "* ]]; then
  echo "\$*" >> "\$FAKE/fetches"
  while [[ -e \$FAKE/hold ]]; do sleep .05; done
fi
exec $real "\$@"
STUB
chmod +x "$tmp/path/git"

git init -q --bare "$tmp/hub.git"
git init -q "$tmp/seed"; cd "$tmp/seed"
echo one > f; git add f; git commit -qm one; git push -q "$tmp/hub.git" main main:side
git clone -q "$tmp/hub.git" "$tmp/repo"
git -C "$tmp/repo" worktree add -q "$tmp/tree" -b w
push() { echo "$1" >> f; git commit -qam "$1"; git push -q "$tmp/hub.git" "HEAD:${2:-main}"; git rev-parse HEAD; }
export PATH="$tmp/path:$PATH"
cd "$tmp"
sync_() { python3 "$bin/fcc-sync" -d "$@"; }
count() { wc -l < "$tmp/fetches" 2>/dev/null || echo 0; }
at() { git -C "$tmp/repo" rev-parse "refs/remotes/origin/$1"; }
reset_() { rm -f "$tmp/fetches" "$tmp/repo/.git/fcc-sync.json"; }
until_() { local i; for ((i = 0; i < 200; i++)); do "$@" && return 0; sleep .05; done; fail "waited for: $*"; }
waiting() { (( $(grep -cE "FLOCK +ADVISORY +WRITE.*:$(stat -c %i "$tmp/repo/.git/fcc-sync.lock") " <(grep -- '->' /proc/locks)) >= $1 )); }

# only the default branch; a second call from another worktree within max-age is free
a=$(git -C "$tmp/seed" rev-parse HEAD); sha=$(cd seed && push two); side=$(cd seed && push s side)
sync_ "$tmp/repo"
[[ $(count) == 1 && $(at main) == "$sha" && $(at side) == "$a" ]] || fail "default branch only"
sync_ "$tmp/tree"; sync_ "$tmp/tree" main; sync_ "$tmp/tree" origin/main
[[ $(count) == 1 ]] || fail "fresh: no second fetch"
# a REF not fetched yet, and max-age 0
sync_ "$tmp/tree" side; [[ $(count) == 2 && $(at side) == "$side" ]] || fail "a new REF is fetched"
sha=$(cd seed && push three)
sync_ "$tmp/tree" --max-age 0; [[ $(count) == 3 && $(at main) == "$sha" ]] || fail "max-age 0"
sleep .2; sync_ "$tmp/tree" --max-age=0.1; [[ $(count) == 4 ]] || fail "too old"
[[ ! -e $tmp/repo/.git/FETCH_HEAD ]] || fail "FETCH_HEAD written"

# bare store and a linked git dir
git clone -q --bare "$tmp/hub.git" "$tmp/bare.git"
sync_ "$tmp/bare.git"; [[ $(git -C bare.git rev-parse refs/remotes/origin/main) == "$sha" ]] || fail "bare"
git clone -q --separate-git-dir "$tmp/apart.git" "$tmp/hub.git" linked
sha=$(cd seed && push four); sync_ "$tmp/linked"
[[ -e apart.git/fcc-sync.json && $(git -C linked rev-parse origin/main) == "$sha" ]] || fail "linked git dir"

# a commit id brings its objects
sha=$(cd seed && push x other); sync_ "$tmp/repo" "$sha"; git -C repo cat-file -e "$sha^{commit}" || fail "commit id"

# who comes while another fetches waits and takes that result: one fetch
reset_; touch hold
sync_ "$tmp/repo" & first=$!
until_ test -s fetches
sync_ "$tmp/tree" & second=$!
until_ waiting 1
rm hold; wait $first; wait $second
[[ $(count) == 1 ]] || fail "waiters fetched again: $(count)"

# max-age 0 does not take a fetch that began before it; those who wait together share the next one
reset_; touch hold
sync_ "$tmp/repo" & first=$!
until_ test -s fetches
sync_ "$tmp/tree" --max-age 0 & second=$!; sync_ "$tmp/repo" --max-age 0 & third=$!
until_ waiting 2
rm hold; wait $first; wait $second; wait $third
[[ $(count) == 2 ]] || fail "max-age 0 while another fetches: $(count)"

# a failure: its code, shared with the waiter, and never remembered
reset_; git -C repo remote set-url origin "$tmp/nowhere"
want=0; git -C repo fetch -q origin main 2> /dev/null || want=$?
rm fetches; touch hold
sync_ "$tmp/repo" 2> err1 & first=$!
until_ test -s fetches
sync_ "$tmp/tree" 2> err2 & second=$!
until_ waiting 1
rm hold; r1=0; r2=0; wait $first || r1=$?; wait $second || r2=$?
[[ $r1 == "$want" && $r2 == "$want" && $(count) == 1 ]] || fail "shared failure: $r1 $r2 $want $(count)"
grep -q nowhere err2 || fail "the waiter is told why"
r=0; sync_ "$tmp/repo" 2> /dev/null || r=$?
[[ $r == "$want" && $(count) == 2 ]] || fail "a failure was remembered"
git -C repo remote set-url origin "$tmp/hub.git"
sync_ "$tmp/repo" && [[ $(count) == 3 ]] || fail "good again"

# kill -9 frees the lock
reset_; touch hold
python3 "$bin/fcc-sync" -d "$tmp/repo" & first=$!
until_ test -s fetches
kill -9 $first; wait $first 2> /dev/null || true
kill -0 $first 2> /dev/null && fail "not killed"
rm hold
timeout 20 python3 "$bin/fcc-sync" -d "$tmp/repo" || fail "lock held after kill -9"
[[ $(count) == 2 ]] || fail "after kill -9: $(count)"

# wrong calls, and the language
for bad in 'main:refs/heads/main' '+main' '--all' 'a b' ''; do
  r=0; sync_ "$tmp/repo" "$bad" 2> /dev/null || r=$?; [[ $r == 2 ]] || fail "accepted '$bad'"
done
r=0; sync_ "$tmp/repo" --max-age x 2> /dev/null || r=$?; [[ $r == 2 ]] || fail "max-age x"
r=0; FCC_LANG=hu sync_ "$tmp" 2> err1 || r=$?; [[ $r == 2 ]] && grep -q 'nem git' err1 || fail "no repository, hu"
r=0; sync_ "$tmp/seed" 2> err1 || r=$?; [[ $r == 2 ]] && grep -q "no remote" err1 || fail "no origin"

# no origin/HEAD: origin is asked for the default branch
reset_; git -C repo remote set-head origin -d; sha=$(cd seed && push five)
sync_ "$tmp/repo"; sync_ "$tmp/repo"
[[ $(count) == 1 && $(at main) == "$sha" ]] || fail "without origin/HEAD"
echo "ok: sync"
