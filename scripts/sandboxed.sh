#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-or-later
# ============================================================================
#  sandboxed.sh — runs a command where a test runs: with this Mac's loopback for
#  a network, and without what its user owns (this-mac.sb). Every lane that runs
#  tests goes through here.
#
#  Usage: scripts/sandboxed.sh <command> [<argument>...]
# ============================================================================

set -euo pipefail

exec sandbox-exec -D HOME="$HOME" -f "$(dirname "${BASH_SOURCE[0]}")/this-mac.sb" "$@"
