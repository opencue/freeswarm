#!/usr/bin/env bash
# Remove free-swarm. Keeps ~/.fcc (keys, worker logs) unless --purge.
set -euo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec bash "$HERE/install.sh" --uninstall "$@"
