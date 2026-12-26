#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-or-later
# ============================================================================
#  prune-spm-cache.sh — strip non-cacheable bloat from SwiftPM scratch dirs
#  right before GitHub Actions saves the cache:
#    - unused sentry-cocoa xcframeworks and non-macOS platform slices (~3.5 GB)
#    - compiled .bundle resource outputs (must never shadow the current commit)
#    - codecov/ raw profiles and reports (can grow to gigabytes per test run)
#    - Clang ModuleCache and SourceKit index stores (~740 MB per config)
#    - intermediate .dSYM bundles inside .build (release dSYM lives beside Dish.app)
#    - downloaded tool archives in .build/tools
#
#  Usage: scripts/prune-spm-cache.sh [scratch-dir ...]
# ============================================================================

set -euo pipefail

if [ "$#" -eq 0 ]; then
    set -- .build
fi

for dir in "$@"; do
    if [ ! -d "$dir" ]; then
        continue
    fi

    sentry_dir="$dir/artifacts/sentry-cocoa"
    if [ -d "$sentry_dir" ]; then
        rm -rf "$sentry_dir"/Sentry-* "$sentry_dir"/SentryObjC-*
        xcfw="$sentry_dir/Sentry/Sentry.xcframework"
        if [ -d "$xcfw" ]; then
            rm -rf "$xcfw"/ios-* "$xcfw"/tvos-* "$xcfw"/watchos-* "$xcfw"/xros-*
        fi
    fi

    find "$dir" -type d \( \
        -name '*.bundle' \
        -o -name 'codecov' \
        -o -name 'ModuleCache' \
        -o -name 'index' \
        -o -name '*.dSYM' \
    \) -prune -exec rm -rf {} +

    rm -f "$dir"/tools/*.zip "$dir"/tools/*.tar.gz

    echo "Pruned cache size for $dir: $(du -sh "$dir" | awk '{print $1}')"
done
