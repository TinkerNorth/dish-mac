#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-or-later
# ============================================================================
#  check-format.sh — SwiftFormat (lint only) and SwiftLint (strict), at the
#  versions scripts/tools.sh pins. ci-local.sh and macos-ci.yml both call it.
#  GITHUB_ACTIONS=true switches SwiftLint to the annotation reporter.
# ============================================================================

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=scripts/tools.sh
. scripts/tools.sh

fetch_swiftformat
fetch_swiftlint

LOG_DIR="$(mktemp -d)"
trap 'rm -rf "$LOG_DIR"' EXIT

# Run SwiftFormat and SwiftLint in parallel; both are read-only checks over the tree.
(
    tools_log "swiftformat --lint"
    "$TOOLS/swiftformat" --version
    # Explicit config: SwiftFormat also reads every parent directory's .swiftformat,
    # which in a worktree under the main checkout is another copy.
    "$TOOLS/swiftformat" --config .swiftformat --lint .
) >"$LOG_DIR/swiftformat.log" 2>&1 &
PID_FORMAT=$!

(
    tools_log "swiftlint --strict"
    "$TOOLS/swiftlint" --version
    if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
        "$TOOLS/swiftlint" lint --strict --reporter github-actions-logging
    else
        "$TOOLS/swiftlint" lint --strict --quiet
    fi
) >"$LOG_DIR/swiftlint.log" 2>&1 &
PID_LINT=$!

STATUS_FORMAT=0
STATUS_LINT=0
wait "$PID_FORMAT" || STATUS_FORMAT=$?
wait "$PID_LINT" || STATUS_LINT=$?

cat "$LOG_DIR/swiftformat.log"
cat "$LOG_DIR/swiftlint.log"

if [ "$STATUS_FORMAT" -ne 0 ] || [ "$STATUS_LINT" -ne 0 ]; then
    exit 1
fi
