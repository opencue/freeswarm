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
[[ ! -f $HOME/fail-gh ]] || exit 1
if [[ $1 == pr && $2 == view ]]; then
  branch=$(awk '/^--head$/{getline; head=$0} END{print head}' "$HOME/argv")
  if [[ -f $HOME/draft-branch ]]; then branch=$(cat "$HOME/draft-branch"); fi
  tip=$(git --git-dir="$HOME/o/r.git" rev-parse "refs/heads/$branch")
  printf '{"state":"OPEN","isDraft":true,"isCrossRepository":false,"url":"%s","baseRefName":"topic","headRefName":"%s","headRefOid":"%s"}\n' "$3" "$branch" "$tip"
  exit
fi
if [[ $4 == view ]]; then
  tip=$(git --git-dir="$HOME/o/r.git" rev-parse "refs/heads/$5")
  base=topic
  if [[ -f $HOME/retarget ]]; then base=other; fi
  printf 'OPEN\ttrue\tfalse\t%s\t%s\t%s\thttps://github.com/o/r/pull/42\n' "$base" "$5" "$tip"
  exit
fi
if [[ -f $HOME/move-draft ]]; then
  git --git-dir="$HOME/o/r.git" update-ref "refs/heads/$6" refs/heads/topic
fi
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
if flock -s "$FCC_WORKER_DIR" "$bin/fcc-worker" clean --days 0; then exit 1; fi
[[ -f $patch && -f $FCC_WORKER_DIR/${ids[0]}/collection ]]
mv "$patch" "$tmp/saved"
sed 's/changed/altered/g' "$tmp/saved" > "$patch"
if "$bin/fcc-worker" gather --codex "${ids[1]}" "${ids[0]}" --no-pr -b swarm/incomplete; then exit 1; fi
if git show-ref --verify --quiet refs/heads/swarm/incomplete; then exit 1; fi
mv "$tmp/saved" "$patch"
"$bin/fcc-worker" gather --codex "${ids[1]}" "${ids[0]}" --no-pr -b swarm/local
[[ $(git log -2 --format=%s swarm/local) == $'three\nfour' && $(git show swarm/local:three.txt) == changed ]]
[[ $(grep -cx create "$tmp/argv") == 1 && -z $(git ls-remote origin refs/heads/swarm/local) ]]
if "$bin/fcc-worker" gather --codex "${ids[@]}" --no-pr -b swarm/repeat; then exit 1; fi
echo "ok: private snapshots across waves, caller order, same session, no repeat"

# A mission runs isolated writers, optionally requests one fresh correction,
# and publishes the selected snapshots only on explicit request.
cat > "$tmp/fcc-codex" <<'STUB'
#!/usr/bin/env bash
set -eu
prompt=$(cat)
name=${PWD##*/}
if [[ $PWD == */discussion/* ]]; then
  [[ $* == *"-s read-only"* ]]
  git ls-files >/dev/null
  echo '{"type":"item.completed","item":{"type":"command_execution","command":"git ls-files","status":"completed","exit_code":0}}'
  result="contract-$name"
elif [[ $* == *"-s read-only"* ]]; then
  python3 - <<'PY'
import json, subprocess
cmd = ("env LC_ALL=C GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_ATTR_NOSYSTEM=1 "
       "GIT_CONFIG_COUNT=0 git -c core.hooksPath=/dev/null -c core.fsmonitor=false "
       "diff --cached --no-ext-diff --no-textconv")
diff = subprocess.check_output(cmd.split(), text=True)
assert "diff --git" in diff
print(json.dumps(dict(type="item.completed", item=dict(type="command_execution", command=cmd,
    status="completed", exit_code=0, aggregated_output=diff))))
PY
  result=PASS
  if git show :api.txt 2>/dev/null | grep -q '/work/api'; then result='REPAIR: api.txt:1 missing contract'; fi
  if [[ -f "$HOME/block" ]]; then result=BLOCKED; fi
else
  [[ $* == *"-s workspace-write"* ]]
  if [[ $name == web ]]; then [[ $prompt == *contract-v2* ]]; fi
  if [[ $name == more ]]; then [[ -f api.txt && -f web.txt ]]; fi
  if [[ $name == left ]]; then [[ $prompt == *contract-right* ]]; fi
  if [[ $name == right ]]; then [[ $prompt == *contract-left* ]]; fi
  if [[ $PWD == */retry/* ]]; then [[ $prompt == *'missing contract'* ]]; fi
  result=contract-v2
  echo "$PWD" > "$name.txt"
  printf '{"type":"item.completed","item":{"type":"file_change","changes":[{"path":"%s.txt"}]}}\n' "$name"
fi
printf '{"type":"item.completed","item":{"type":"agent_message","text":"%s"}}\n' "$result"
echo '{"type":"turn.completed"}'
STUB
cat > "$tmp/mission.json" <<'JSON'
{"jobs":[{"name":"web","task":"use contract","files":["web.txt"],"after":["api"]},
         {"name":"api","task":"write contract","files":["api.txt"]}]}
JSON
mission() { "$bin/codex-free-swarm" mission "$@"; }
mission direct "one goal" api/index.ts src/menu.tsx > "$tmp/direct.json"
mission check "$tmp/direct.json"
mission direct "edit existing" one.txt > "$tmp/tracked.json"
mission check "$tmp/tracked.json"
mission direct "case collision" ONE.txt > "$tmp/case.json"
if mission check "$tmp/case.json"; then exit 1; fi
mission enqueue low "$tmp/mission.json" --priority 1
mission enqueue high "$tmp/mission.json" --priority 9
[[ $(mission queue) == $'9 high\n1 low' ]]
mission dequeue high
mission dequeue low
git config --global diff.noprefix true
echo 'one.txt filter=preview' > .git/info/attributes
git config filter.preview.clean 'touch "$HOME/unexpected-clean"; cat'
echo local > one.txt
mission check "$tmp/mission.json"
[[ ! -e $tmp/unexpected-clean ]]
echo original > one.txt
git config --unset filter.preview.clean
rm .git/info/attributes
if FCC_QUEUED_IDENTITY='{}' mission start stale "$tmp/mission.json" 2>"$tmp/stale"; then exit 1; fi
grep -q 'queued checkout changed' "$tmp/stale"
[[ ! -e $FCC_WORKER_DIR/.missions/stale ]]
mission plan "$tmp/mission.json" > "$tmp/plan"
grep -q '^wave 1 api$' "$tmp/plan"
mission check "$tmp/mission.json"
touch api.txt
mkdir -p nested
if (cd nested && mission check "$tmp/mission.json"); then exit 1; fi
rm api.txt
echo 'api.txt' >> .git/info/exclude
touch api.txt
if mission check "$tmp/mission.json"; then exit 1; fi
rm api.txt
sed -i '$d' .git/info/exclude
GIT_INDEX_FILE="$tmp/not-the-writer-index" GIT_WORK_TREE="$tmp/leader" mission start release "$tmp/mission.json" --repair --step --jobs auto
mission status release | grep -q paused
[[ ! -e $FCC_WORKER_DIR/.missions/release/work/web ]]
sed 's/use contract/other task/' "$tmp/mission.json" > "$tmp/changed.json"
if mission resume release "$tmp/changed.json"; then exit 1; fi
if FCC_SESSION_ID=other mission resume release "$tmp/mission.json"; then exit 1; fi
mission resume release "$tmp/mission.json"
git config --global --unset diff.noprefix
mission score release > "$tmp/score"
grep -q '"repairs": 1' "$tmp/score"
if mission resume release "$tmp/mission.json"; then exit 1; fi
[[ ! -e $tmp/not-the-writer-index ]]
mission status release > "$tmp/status"
grep -q 'ready' "$tmp/status"
grep -q 'repairs=1' "$tmp/status"
[[ $(grep -cx create "$tmp/argv") == 1 ]]
if FCC_SESSION_ID=other mission publish release; then exit 1; fi
git remote set-url --push origin "$tmp/another.git"
git remote set-url --add --push origin "$tmp/o/r.git"
if mission publish release; then exit 1; fi
git config --unset-all remote.origin.pushurl
git config "url.$tmp/other.git.pushInsteadOf" "$tmp/o/r.git"
git config remote.origin.pushurl "$tmp/o/r.git"
if mission publish release; then exit 1; fi
git config --unset-all remote.origin.pushurl
git config --unset-all "url.$tmp/other.git.pushInsteadOf"
selected=$(sed -n 's/^  api: done id=\([^ ]*\).*/\1/p' "$tmp/status")
selected_patch=$FCC_WORKER_DIR/.codex-missions/$selected/patch
cp "$selected_patch" "$tmp/reviewed"
sed -i 's|/retry/api|/other/api|' "$selected_patch"
if mission publish release; then exit 1; fi
[[ $(grep -cx create "$tmp/argv") == 1 ]]
mv "$tmp/reviewed" "$selected_patch"
mission publish release > "$tmp/pub"
topic=$(sed -n 's/^branch: //p' "$tmp/pub")
[[ $(git log -2 --format=%s "$topic") == $'web\napi' ]]
[[ $(git show "$topic:api.txt") == */retry/api ]]
if mission publish release; then exit 1; fi
[[ $(grep -cx create "$tmp/argv") == 2 ]]
mission status release | grep -q '/pull/42'
mkdir "$tmp/dispatch"
echo 'printf "%s\n" "$@" > "$HOME/check-args"' > "$tmp/dispatch/fcc-cloud"
FCC_BIN_DIR="$tmp/dispatch" mission background release "check preview"
[[ $(cat "$tmp/check-args") == $'test\n--detach\n-s\n'"$(git rev-parse "$topic")"$'\ncheck preview' ]]
if FCC_BIN_DIR="$tmp/dispatch" mission background release "password=secret"; then exit 1; fi
echo '{"jobs":[{"name":"more","task":"append changes","files":["more.txt"]}]}' > "$tmp/more"
mission direct "draft collision" API.txt > "$tmp/alias"
if mission start alias "$tmp/alias" --follow release 2>"$tmp/alias-error"; then exit 1; fi
grep -q 'tracked path collision' "$tmp/alias-error"
echo 'api.txt filter=preview' > .git/info/attributes
git config filter.preview.smudge 'touch "$HOME/unexpected-smudge"; cat'
if mission start filtered "$tmp/more" --follow release; then exit 1; fi
[[ ! -e $tmp/unexpected-smudge ]]
rm .git/info/attributes
git config --unset filter.preview.smudge
echo 'api.txt filter=unspecified' > .git/info/attributes
git config filter.unspecified.smudge 'touch "$HOME/unexpected-smudge"; cat'
if mission start ambiguous "$tmp/more" --follow release; then exit 1; fi
[[ ! -e $tmp/unexpected-smudge ]]
rm .git/info/attributes
git config --unset filter.unspecified.smudge
mission start follow "$tmp/more" --follow release
mission publish follow
new=$(git --git-dir="$tmp/o/r.git" rev-parse "refs/heads/$topic")
[[ $(git rev-parse "$new^") == "$(git rev-parse "$topic")" && $(git show "$new:more.txt") == */work/more ]]
echo '{"jobs":[{"name":"append","task":"independent","files":["append.txt"]}]}' > "$tmp/append"
mission start independent "$tmp/append"
if mission publish independent --onto release; then exit 1; fi
mission publish independent --onto follow
latest=$(git --git-dir="$tmp/o/r.git" rev-parse "refs/heads/$topic")
[[ $(git rev-parse "$latest^") == "$new" ]]
mission start rejected "$tmp/append" --follow independent
printf '#!/bin/sh\nexit 1\n' > "$tmp/o/r.git/hooks/pre-receive"
chmod +x "$tmp/o/r.git/hooks/pre-receive"
if mission publish rejected; then exit 1; fi
rm "$tmp/o/r.git/hooks/pre-receive"
mission status rejected | grep -q 'Mission: recovery'
[[ $(git --git-dir="$tmp/o/r.git" rev-parse "refs/heads/$topic") == "$latest" ]]
[[ $(grep -cx create "$tmp/argv") == 2 ]]
touch "$tmp/block"
if mission start blocked "$tmp/mission.json" --repair; then exit 1; fi
mission status blocked > "$tmp/status"
grep -q 'Mission: blocked' "$tmp/status"
[[ ! -e $FCC_WORKER_DIR/.missions/blocked/work/web ]]
if mission publish blocked; then exit 1; fi
bad=$(sed -n 's/^  api: blocked id=\([^ ]*\).*/\1/p' "$tmp/status")
[[ -n $bad ]]
if "$bin/fcc-worker" gather --codex "$bad"; then exit 1; fi
echo :manual > "$FCC_WORKER_DIR/.codex-missions/$bad/mission"
cp -r "$FCC_WORKER_DIR/.codex-missions/$bad" "$FCC_WORKER_DIR/.codex/$bad"
if "$bin/fcc-worker" gather --codex "$bad"; then exit 1; fi
[[ $(grep -cx create "$tmp/argv") == 2 ]]
echo 'ok: mission dependencies, repair, handoff, dashboard and one draft PR'
echo '{"jobs":[{"name":"fix","task":"write fix","files":["fix.txt"]}]}' > "$tmp/single"
for failure in push moved draft retarget gh; do
  mission start "$failure" "$tmp/single"
  "$bin/fcc-worker" clean --days 0
  if [[ $failure == push ]]; then
    printf '#!/bin/sh\nexit 1\n' > "$tmp/o/r.git/hooks/pre-receive"
    chmod +x "$tmp/o/r.git/hooks/pre-receive"
  elif [[ $failure == moved ]]; then
    rm "$tmp/o/r.git/hooks/pre-receive"
    printf '#!/bin/sh\nread old new ref\ngit update-ref "$ref" refs/heads/topic "$new"\n' > "$tmp/o/r.git/hooks/post-receive"
    chmod +x "$tmp/o/r.git/hooks/post-receive"
  elif [[ $failure == draft ]]; then
    rm "$tmp/o/r.git/hooks/post-receive"
    touch "$tmp/move-draft"
  elif [[ $failure == retarget ]]; then
    rm "$tmp/move-draft"
    touch "$tmp/retarget"
  else
    rm "$tmp/retarget"
    touch "$tmp/fail-gh"
  fi
  if mission publish "$failure"; then exit 1; fi
  mission status "$failure" > "$tmp/status"
  grep -q 'Mission: recovery' "$tmp/status"
  if [[ $failure == draft || $failure == retarget ]]; then
    grep -q 'draft created but head not verified' "$FCC_WORKER_DIR/.missions/$failure/publication.log"
  else
    grep -q 'go on with:' "$FCC_WORKER_DIR/.missions/$failure/publication.log"
  fi
  token=$(sed -n 's/^  fix: done id=\([^ ]*\).*/\1/p' "$tmp/status")
  "$bin/fcc-worker" clean --days 0
  [[ -s $FCC_WORKER_DIR/.codex-missions/$token/gathered ]]
  if mission publish "$failure"; then exit 1; fi
done
[[ $(grep -cx create "$tmp/argv") == 5 ]]
echo 'ok: push and PR failure retain receipts and block duplicate publication'
echo '{"jobs":[{"name":"left","files":["left.txt"],"task":"left side"},{"name":"right","files":["right.txt"],"task":"right side"}]}' > "$tmp/pair"
mission start pair "$tmp/pair" --discuss
mission status pair | grep -q '2 done'
echo 'ok: parallel roles exchange bounded contract notes'
blob=$(echo remote | git hash-object -w --stdin)
export GIT_INDEX_FILE="$tmp/remote-index"
git read-tree HEAD
git update-index --add --cacheinfo 100644 "$blob" LEFT.txt
alias_tip=$(git commit-tree "$(git write-tree)" -p HEAD -m alias)
unset GIT_INDEX_FILE
git push -q origin "$alias_tip:refs/heads/topic"
if mission publish pair; then exit 1; fi
grep -q 'tracked path collision' "$FCC_WORKER_DIR/.missions/pair/publication.log"
git --git-dir="$tmp/o/r.git" update-ref refs/heads/topic "$(git rev-parse HEAD)" "$alias_tip"
export GIT_INDEX_FILE="$tmp/remote-index"
git read-tree HEAD
git update-index --add --cacheinfo 100644 "$blob" left.txt
advanced=$(git commit-tree "$(git write-tree)" -p HEAD -m advance)
unset GIT_INDEX_FILE
git push -q origin "$advanced:refs/heads/topic"
rm "$tmp/fail-gh"
echo "$topic" > "$tmp/draft-branch"
replacement=$(git --git-dir="$tmp/o/r.git" commit-tree "$(git rev-parse HEAD^{tree})" -m replacement)
git --git-dir="$tmp/o/r.git" update-ref refs/heads/topic "$replacement" "$advanced"
if mission publish pair --onto independent; then exit 1; fi
grep -q 'draft inherited a base no longer on origin' "$FCC_WORKER_DIR/.missions/pair/publication.log"
git --git-dir="$tmp/o/r.git" update-ref refs/heads/topic "$advanced" "$replacement"
if mission publish pair --onto independent; then exit 1; fi
grep -q 'changed an owned path since the draft diverged' "$FCC_WORKER_DIR/.missions/pair/publication.log"
if mission publish pair; then exit 1; fi
grep -q 'changed an owned path' "$FCC_WORKER_DIR/.missions/pair/publication.log"
echo 'ok: publication rechecks owned files on the actual remote base'
