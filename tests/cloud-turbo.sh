#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
ln -s "$root/bin/codex-free-swarm" "$tmp/swarm"
cd "$tmp"
export HOME="$tmp"
# A full install copies only COMMANDS, while a symlink points at the checkout.
source "$root/scripts/commands.sh"
mkdir installed
for file in "${COMMANDS[@]}"; do
  [[ -x $root/bin/$file ]] || { echo "Missing executable: $file" >&2; exit 1; }
  install -m 755 "$root/bin/$file" installed/
done
"$tmp/swarm" turbo --help > help
for tool in storage governor registry drafts context recovery cost dashboard autopilot \
            matrix pool control coordinator efficiency visual video critic gallery; do
  grep -qw "$tool" help
  "$tmp/swarm" turbo "$tool" --help > usage 2>&1 || { cat usage; exit 1; }
  test -s usage
  installed/codex-free-swarm turbo "$tool" --help > usage 2>&1 || { cat usage; exit 1; }
  test -s usage
done
for bad in '../matrix' '--cloud' 'unknown'; do
  rc=0
  "$tmp/swarm" turbo "$bad" >/dev/null 2>&1 || rc=$?
  [[ $rc == 2 ]]
done

# Simulate the launcher with and without a session URL. Never submit to Claude.
export FCC_WORKER_DIR="$tmp/workers" FCC_CLOUD_WATCH_LIMIT=0
source <(sed '/^case ${1:-} in/,$d' installed/fcc-cloud)
id=1231-000000-limited-abcd
dir=$ROOT/$id
mkdir -p "$dir"
printf 'tree=%s\nconfig=\n' "$tmp" > "$dir/job"
printf 'test\n' > "$dir/brief"
title() { echo fixture; }
drop_start() { :; }
CLAUDE=$tmp/claude
printf '#!/bin/sh\necho "Too many tasks at once"\nexit 1\n' > "$CLAUDE"
chmod +x "$CLAUDE"
rc=0; launch "$id" || rc=$?
[[ $rc == 75 && -e $dir/queued && $(job_limit "$id") == '0 '* ]]
rm "$dir/queued"
printf '#!/bin/sh\necho "https://claude.ai/code/session_Test1"\necho "Too many tasks at once"\n' > "$CLAUDE"
launch "$id"
[[ ! -e $dir/queued && $(get "$id" session) == session_Test1 && -s $dir/task-limit ]]
echo 1 > "$(limit_file "")"
[[ $(job_limit "$id") != '0 '* ]]
installed/fcc-cloud capacity "$id" --reported
[[ $(job_limit "$id") == '0 '* ]]
printf '#!/bin/sh\ncat >/dev/null\necho "FCC-CAPACITY limited"\n' > "$tmp/ego-browser"
chmod +x "$tmp/ego-browser"
PATH="$tmp:$PATH" installed/fcc-cloud capacity "$id"
echo 1 > "$(limit_file "")"
printf '#!/bin/sh\nexit 1\n' > "$tmp/ego-browser"
rc=0; PATH="$tmp:$PATH" installed/fcc-cloud capacity "$id" || rc=$?
[[ $rc == 96 && $(job_limit "$id") != '0 '* ]]
installed/fcc-cloud capacity "$id" --reported
printf 'config=%s\n' "$tmp/other" >> "$dir/job"
[[ $(job_limit "$id") != '0 '* ]]
printf '#!/bin/sh\necho "permission denied"\nexit 1\n' > "$CLAUDE"
rc=0; launch "$id" || rc=$?
[[ $rc == 1 && ! -e $dir/queued ]]
echo "ok: capacity wait is scoped, a known session is never relaunched"

# Dispatch resolves HEAD again after planning. Only the approved object can be published.
(
  git() { case "$1" in remote) echo origin ;; rev-parse) printf '%040d\n' 1 ;; status) : ;; *) exit 99 ;; esac; }
  cloud_origin() { :; }
  on_github() { :; }
  FCC_CLOUD_APPROVED_SHA=$(printf '%040d' 1)
  cmd_check
  rc=0; ( FCC_CLOUD_APPROVED_SHA=$(printf '%040d' 2); cmd_check ) || rc=$?
  [[ $rc == 2 ]]
)
