#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-or-later
# ============================================================================
#  sandboxed.sh — runs a command where a test runs: with this Mac's loopback for
#  a network, and without what its user owns (this-mac.sb). Every lane that runs
#  tests goes through here. A macOS that reads the profile another way would run
#  them all unprotected and green, so the sandbox first has to refuse two things.
#
#  Usage: scripts/sandboxed.sh <command> [<argument>...]
# ============================================================================

set -euo pipefail

SANDBOX=(sandbox-exec -D HOME="$HOME" -f "$(dirname "${BASH_SOURCE[0]}")/this-mac.sb")

must_refuse() {
    local said
    said="$("${SANDBOX[@]}" "$@" 2>&1 < /dev/null)" || true
    case "$said" in
        *"Operation not permitted"*) ;;
        *) echo "this-mac.sb lets a test through: $* (${said:-no complaint})" >&2; exit 1 ;;
    esac
}
must_refuse head -c 1 "$HOME/Library/Keychains/login.keychain-db"
must_refuse nc -v -z -w 2 192.0.2.1 9 # an address that is nobody's (TEST-NET-1)

exec "${SANDBOX[@]}" "$@"
