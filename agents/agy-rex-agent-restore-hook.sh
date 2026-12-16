#!/usr/bin/env bash
# Forward Antigravity CLI (agy / agyb / agyc / ...) hooks to rex-agent-restore
# with the real user HOME so shadow-HOME accounts share the Rex pane state dir.
set -euo pipefail

export HOME="${AGY_REAL_HOME:-${HOME}}"
exec /opt/homebrew/bin/rex-agent-restore hook antigravity
