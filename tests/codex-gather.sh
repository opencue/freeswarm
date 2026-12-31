#!/usr/bin/env bash
# Real scheduler and Git, fake local Codex, origin and gh. No account or network.
set -euo pipefail
bin=$(cd "$(dirname "$0")/../bin" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME=$tmp PATH="$tmp:$(getconf PATH)" FCC_SESSION_ID=wave FCC_WORKER_DIR="$tmp/jobs"
export FCC_MAX_LOAD_PER_CPU=0 FCC_MIN_FREE_MB=0 FCC_MAX_ACTIVE=4 FCC_FREE_RETRIES=0
export FCC_DIAG_CACHE="$tmp/diag.json" FCC_CLAUDE_BIN=/bin/false FCC_BIN_DIR="$bin"
unset CODEX_THREAD_ID TMUX TMUX_PANE FCC_URL FCC_HOME CLAUDE_CODE_SESSION_ID
printf '{"ts":%s,"states":{"a/one":{"state":"ok"}}}\n' "$(date +%s)" > "$FCC_DIAG_CACHE"
ln -s /bin/false "$tmp/systemd-run"
ln -s /bin/true "$tmp/systemctl"
ln -s /bin/true "$tmp/codex"
cat > "$tmp/fcc-codex" <<'STUB'
#!/usr/bin/env bash
set -eu
[[ $* == *"-s workspace-write"* ]]
cat >/dev/null
file=${PWD##*/}.txt
if [[ -f "$HOME/hidden" ]]; then echo hidden > private.txt; fi
if [[ -f "$HOME/stage" ]]; then git rm -q --cached -- "$file"; fi
if [[ $file == two.txt ]]; then printf 'chang\351\n' > "$file"; else echo changed > "$file"; fi
printf '{"type":"item.completed","item":{"type":"file_change","changes":[{"path":"%s"}]}}\n' "$file"
echo '{"type":"item.completed","item":{"type":"agent_message","text":"done"}}'
echo '{"type":"turn.completed"}'
STUB
cat > "$tmp/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" >> "$HOME/argv"
echo https://github.com/o/r/pull/42
STUB
chmod +x "$tmp/fcc-codex" "$tmp/gh"
export GIT_CONFIG_GLOBAL=$tmp/config
printf '[user]\n name = t\n email = t@t\n' > "$GIT_CONFIG_GLOBAL"
git init -q --bare "$tmp/o/r.git"
git init -q -b topic "$tmp/leader"
cd "$tmp/leader"
echo original > one.txt
git add one.txt; git commit -qm base
git remote add origin "$tmp/o/r.git"; git push -q origin topic
git tag topic
for w in one two wrong three four; do git worktree add -q --detach "$tmp/$w"; done
echo 'unrelated' > mine
row() { echo "codex | $1 | $tmp/$1 | write | OWNS: $2"; }
row one one.txt > "$tmp/tasks"
echo "free | wrong | $tmp/wrong | read | lookup" >> "$tmp/tasks"
if "$bin/codex-free-swarm" --codex "$tmp/tasks"; then exit 1; fi
[[ $(cat "$tmp/one/one.txt") == original && ! -e $tmp/argv ]]
row three three.txt > "$tmp/tasks"
row wrong other.txt >> "$tmp/tasks"
if "$bin/codex-free-swarm" --codex --gather "$tmp/tasks"; then exit 1; fi
[[ -f $tmp/wrong/wrong.txt && ! -e $tmp/argv && -z $(ls -A "$FCC_WORKER_DIR/.codex") ]]
rm "$tmp/three/three.txt"
echo private.txt >> .git/info/exclude
touch "$tmp/hidden"
row three 'three.txt, private.txt' > "$tmp/tasks"
if "$bin/codex-free-swarm" --codex --collect "$tmp/tasks"; then exit 1; fi
[[ -f $tmp/three/three.txt && -f $tmp/three/private.txt && -z $(ls -A "$FCC_WORKER_DIR/.codex") ]]
rm "$tmp/hidden" "$tmp/three/three.txt" "$tmp/three/private.txt"
echo private > "$tmp/one/private.txt"
row one private.txt > "$tmp/tasks"
if "$bin/codex-free-swarm" --codex --collect "$tmp/tasks"; then exit 1; fi
[[ $(cat "$tmp/one/one.txt") == original ]]
git -C "$tmp/one" update-index --skip-worktree one.txt
row one one.txt > "$tmp/tasks"
if "$bin/codex-free-swarm" --codex --collect "$tmp/tasks"; then exit 1; fi
git -C "$tmp/one" update-index --no-skip-worktree one.txt
git -C "$tmp/one" update-index --assume-unchanged one.txt
if "$bin/codex-free-swarm" --codex --collect "$tmp/tasks"; then exit 1; fi
git -C "$tmp/one" update-index --no-assume-unchanged one.txt
git -C "$tmp/one" update-index --add --cacheinfo "160000,$(git rev-parse HEAD),nested"
if "$bin/codex-free-swarm" --codex --collect "$tmp/tasks" 2>"$tmp/error"; then exit 1; fi
grep -q 'without submodules' "$tmp/error"
git -C "$tmp/one" update-index --force-remove nested
echo 'one.txt filter=custom' > .git/info/attributes
git config filter.custom.clean 'touch "$HOME/filter-ran"; cat'
if "$bin/codex-free-swarm" --codex --collect "$tmp/tasks"; then exit 1; fi
[[ ! -e $tmp/filter-ran ]]
git config --unset filter.custom.clean
[[ $(cat "$tmp/one/one.txt") == changed && -z $(ls -A "$FCC_WORKER_DIR/.codex") ]]
rm .git/info/attributes
echo original > "$tmp/one/one.txt"
touch "$tmp/stage"
echo one.txt >> .git/info/exclude
if "$bin/codex-free-swarm" --codex --collect "$tmp/tasks"; then exit 1; fi
[[ $(git -C "$tmp/one" diff --cached --name-only) == one.txt && -z $(ls -A "$FCC_WORKER_DIR/.codex") ]]
rm "$tmp/stage"
git -C "$tmp/one" restore --staged --worktree one.txt
echo 'two.txt working-tree-encoding=ISO-8859-1' > .git/info/attributes
row one one.txt > "$tmp/tasks"
row two two.txt >> "$tmp/tasks"
"$bin/codex-free-swarm" --codex --gather "$tmp/tasks" > "$tmp/out"
branch=$(sed -n 's/^branch: //p' "$tmp/out")
[[ $(git rev-list --count "HEAD..$branch") == 2 && $(git show "$branch:one.txt") == changed &&
   $(git show "$branch:two.txt") == changé && $(git status --porcelain) == '?? mine' ]]
[[ $(git ls-remote origin "refs/heads/$branch" | cut -f1) == "$(git rev-parse "$branch")" ]]
git -C "$tmp/two" diff --cached --quiet
rm .git/info/attributes
[[ $(grep -cx create "$tmp/argv") == 1 ]]
grep -qx -- --draft "$tmp/argv"; grep -qx topic "$tmp/argv"
read -ra ids <<< "$(sed -n 's/^collected: fcc-worker gather --codex //p' "$tmp/out")"
[[ ${#ids[@]} == 2 ]]
if "$bin/fcc-worker" gather --codex "${ids[@]}" -b swarm/twice; then exit 1; fi
[[ $(grep -cx create "$tmp/argv") == 1 ]]
echo "ok: FCC Codex only, owned edits, two commits, one draft PR on the leader base"

ids=()
for w in three four; do
  row "$w" "$w.txt" > "$tmp/tasks"
  "$bin/codex-free-swarm" --codex --collect "$tmp/tasks" > "$tmp/out"
  ids+=("$(sed -n 's/^collected: fcc-worker gather --codex //p' "$tmp/out")")
  echo later > "$tmp/$w/$w.txt"
done
if FCC_SESSION_ID=other "$bin/fcc-worker" gather --codex "${ids[@]}" --no-pr; then exit 1; fi
patch=$FCC_WORKER_DIR/.codex/${ids[0]}/patch
mv "$patch" "$tmp/saved"
echo invalid > "$patch"
if "$bin/fcc-worker" gather --codex "${ids[1]}" "${ids[0]}" --no-pr -b swarm/incomplete; then exit 1; fi
if git show-ref --verify --quiet refs/heads/swarm/incomplete; then exit 1; fi
mv "$tmp/saved" "$patch"
"$bin/fcc-worker" gather --codex "${ids[1]}" "${ids[0]}" --no-pr -b swarm/local
[[ $(git log -2 --format=%s swarm/local) == $'three\nfour' && $(git show swarm/local:three.txt) == changed ]]
[[ $(grep -cx create "$tmp/argv") == 1 && -z $(git ls-remote origin refs/heads/swarm/local) ]]
if "$bin/fcc-worker" gather --codex "${ids[@]}" --no-pr -b swarm/repeat; then exit 1; fi
echo "ok: private snapshots across waves, caller order, same session, no repeat"
