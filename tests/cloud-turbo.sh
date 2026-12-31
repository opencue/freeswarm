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
