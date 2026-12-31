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
echo changed > "$file"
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
for w in one two wrong; do git worktree add -q --detach "$tmp/$w"; done
echo 'unrelated' > mine
row() { echo "codex | $1 | $tmp/$1 | write | OWNS: $2"; }
row one one.txt > "$tmp/tasks"
echo "free | wrong | $tmp/wrong | read | lookup" >> "$tmp/tasks"
if "$bin/codex-free-swarm" --codex "$tmp/tasks"; then exit 1; fi
[[ $(cat "$tmp/one/one.txt") == original && ! -e $tmp/argv ]]
row wrong other.txt > "$tmp/tasks"
if "$bin/codex-free-swarm" --codex --gather "$tmp/tasks"; then exit 1; fi
[[ -f $tmp/wrong/wrong.txt && ! -e $tmp/argv ]]
row one one.txt > "$tmp/tasks"
row two two.txt >> "$tmp/tasks"
"$bin/codex-free-swarm" --codex --gather "$tmp/tasks" > "$tmp/out"
branch=$(sed -n 's/^branch: //p' "$tmp/out")
[[ $(git rev-list --count "topic..$branch") == 2 && $(git show "$branch:one.txt") == changed &&
   $(git show "$branch:two.txt") == changed && $(git status --porcelain) == '?? mine' ]]
[[ $(git ls-remote origin "refs/heads/$branch" | cut -f1) == "$(git rev-parse "$branch")" ]]
[[ $(grep -cx create "$tmp/argv") == 1 ]]
grep -qx -- --draft "$tmp/argv"; grep -qx topic "$tmp/argv"
read -ra ids <<< "$(sed -n 's/^collected: fcc-worker gather --codex //p' "$tmp/out")"
[[ ${#ids[@]} == 2 ]]
if "$bin/fcc-worker" gather --codex "${ids[@]}" -b swarm/twice; then exit 1; fi
[[ $(grep -cx create "$tmp/argv") == 1 ]]
echo "ok: FCC Codex only, owned edits, two commits, one draft PR on the leader base"
