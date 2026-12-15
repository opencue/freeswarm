#!/usr/bin/env bash
# Remove free-swarm. Keeps ~/.fcc (keys, worker logs) unless --purge.
set -euo pipefail
HERE=$(dirname -- "$(realpath -- "$0")")
# Resolve this wrapper (including symlinks) before delegating. The installer's
# uninstall branch holds the same checkout lock and verifies all receipts.
exec bash "$HERE/install.sh" --uninstall "$@"
