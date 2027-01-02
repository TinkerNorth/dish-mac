#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-or-later
# ============================================================================
#  build-and-test.sh — the debug build with tests and coverage, the String
#  Catalog compiled where SwiftPM copied it verbatim, then `swift test`.
#  ci-local.sh and macos-ci.yml both call it.
#
#  The tests run in a sandbox (sandboxed.sh) that lets them reach this Mac's
#  loopback alone. DISH_LIVE_NETWORK=1 runs the few classes that ask the mDNS
#  daemon and the router outside it; anywhere else those tests skip.
#
#  Usage: scripts/build-and-test.sh [--no-tests]
# ============================================================================

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

RUN_TESTS=1
for arg in "$@"; do
    case "$arg" in
        --no-tests) RUN_TESTS=0 ;;
        *) echo "unknown option: $arg" >&2; exit 2 ;;
    esac
done

export DISH_COVERAGE_MCDC="${DISH_COVERAGE_MCDC:-1}"

echo "== verify generated docs/TEST_MAP.md =="
python3 -B -I scripts/generate_test_map.py --check

echo "== swift build --build-tests (debug, warnings are errors, coverage + C MC/DC) =="
swift build --build-tests --enable-code-coverage --disable-index-store

# Some toolchains' SwiftPM copies the String Catalog verbatim, which nothing
# reads at run time; the tests read the compiled tables.
echo "== compile the String Catalog where SwiftPM copied it =="
find .build -type d -name 'Dish_Dish.bundle' -exec ./scripts/compile-catalog.sh {} \;

if [ "$RUN_TESTS" -eq 1 ]; then
    echo "== swift test =="
    BIN_DIR="$(swift build --build-tests --enable-code-coverage --show-bin-path)"
    CODECOV_JSON="$(swift test --skip-build --enable-code-coverage --show-codecov-path)"
    CODECOV_DIR="$(dirname "$CODECOV_JSON")"
    rm -rf "$CODECOV_DIR"
    mkdir -p "$CODECOV_DIR"

    WORK_DIR="$(mktemp -d)"
    trap 'rm -rf "$WORK_DIR"' EXIT

    # `swift test --parallel --enable-code-coverage` spawns one xctest process
    # (and one .profraw file) per test method — 3,400+ processes and ~5 GB of
    # raw profiles that take >2 minutes just for llvm-profdata to merge.
    # Sharding test classes across a small pool of xctest workers runs every
    # test concurrently with ~6 .profraw files and merges coverage in ~1 s.
    swift test list --skip-build --disable-swift-testing 2>/dev/null \
        | awk '/^[A-Za-z0-9_]+\.[A-Za-z0-9_]+\// { sub(/\/.*/, ""); print }' \
        | LC_ALL=C sort -u > "$WORK_DIR/classes.txt"

    CLASS_COUNT="$(wc -l < "$WORK_DIR/classes.txt" | tr -d '[:space:]')"
    if [ "$CLASS_COUNT" -eq 0 ]; then
        echo "No XCTest class was listed: the listing is broken." >&2
        exit 1
    fi

    WORKERS="${DISH_TEST_WORKERS:-8}"
    if [ "$CLASS_COUNT" -lt "$WORKERS" ]; then
        WORKERS="$CLASS_COUNT"
    fi

    # The live classes leave the others for a shard of their own, the one after the last.
    if [ "${DISH_LIVE_NETWORK:-0}" = "1" ]; then
        LIVE_SHARD="$WORK_DIR/shard-${WORKERS}.txt"
        grep -rl "try requireLiveNetwork()" Tests/DishEngineTests --include='*Tests.swift' \
            | sed -E 's#^.*/([^/]+)\.swift$#DishEngineTests.\1#' > "$LIVE_SHARD"
        grep -vxFf "$LIVE_SHARD" "$WORK_DIR/classes.txt" > "$WORK_DIR/kept.txt"
        mv "$WORK_DIR/kept.txt" "$WORK_DIR/classes.txt"
    fi

    # Round-robin across alphabetically sorted classes spreads adjacent live /
    # integration suites evenly across all workers.
    awk -v n="$WORKERS" -v dir="$WORK_DIR" '{
        idx = (NR - 1) % n
        print >> (dir "/shard-" idx ".txt")
    }' "$WORK_DIR/classes.txt"

    COMBINED_BUNDLE="$BIN_DIR/DishPackageTests.xctest"
    PIDS=()
    for ((i = 0; i <= WORKERS; i++)); do
        SHARD_FILE="$WORK_DIR/shard-${i}.txt"
        [ -s "$SHARD_FILE" ] || continue
        (
            run_xctest() {
                if [ "$i" -eq "$WORKERS" ]; then
                    xcrun xctest "$@"
                else
                    scripts/sandboxed.sh xcrun xctest "$@"
                fi
            }
            if [ -d "$COMBINED_BUNDLE" ]; then
                CLASSES_CSV="$(paste -sd, "$SHARD_FILE")"
                LLVM_PROFILE_FILE="${CODECOV_DIR}/shard-${i}.profraw" \
                    run_xctest -XCTest "$CLASSES_CSV" "$COMBINED_BUNDLE"
            else
                # Swift Build produces one .xctest bundle per test target.
                # Group each shard's classes by target and merge profiles with %m.
                shard_status=0
                while IFS= read -r target; do
                    [ -n "$target" ] || continue
                    bundle="$BIN_DIR/${target}.xctest"
                    target_csv="$(awk -v t="$target." 'index($0, t) == 1' "$SHARD_FILE" | paste -sd, -)"
                    LLVM_PROFILE_FILE="${CODECOV_DIR}/shard-${i}-%m.profraw" \
                        run_xctest -XCTest "$target_csv" "$bundle" || shard_status=$?
                done < <(cut -d. -f1 "$SHARD_FILE" | LC_ALL=C sort -u)
                exit "$shard_status"
            fi
        ) > "$WORK_DIR/shard-${i}.log" 2>&1 &
        PIDS+=("$!")
    done

    FAILED=0
    for ((i = 0; i < ${#PIDS[@]}; i++)); do
        s=0
        wait "${PIDS[$i]}" || s=$?
        if [ "$s" -ne 0 ]; then
            FAILED=1
            echo "--- shard ${i} FAILED (exit ${s}) ---" >&2
            grep -E "failed|error:|Executed |Test Case .* failed" "$WORK_DIR/shard-${i}.log" >&2 || tail -n 80 "$WORK_DIR/shard-${i}.log" >&2
        else
            summary="$(grep -E "Test Suite 'Selected tests' passed|Executed " "$WORK_DIR/shard-${i}.log" | tail -n 2 | tr '\n' ' ')"
            echo "[shard ${i}] ${summary}"
        fi
    done

    TOTAL_EXECUTED="$(awk '/Test Suite '\''Selected tests'\''/{getline; if ($1 == "Executed") sum += $2} END {print sum + 0}' "$WORK_DIR"/shard-*.log)"
    TOTAL_SKIPPED="$(awk '/Test Suite '\''Selected tests'\''/{getline; if ($1 == "Executed" && match($0, /with [0-9]+ tests? skipped/)) { s = substr($0, RSTART, RLENGTH); split(s, a, " "); sum += a[2] }} END {print sum + 0}' "$WORK_DIR"/shard-*.log)"
    echo "Executed ${TOTAL_EXECUTED} XCTest tests (${TOTAL_SKIPPED} skipped) across ${CLASS_COUNT} classes in ${WORKERS} shards."
    # XCTest writes "<file>:<line>: -[<Target>.<Class> <test>] : Test skipped - <why>".
    sed -nE 's/^.*: -\[([^]]+)\] : Test skipped/  skipped: \1/p' "$WORK_DIR"/shard-*.log | LC_ALL=C sort

    if [ "$TOTAL_EXECUTED" -eq 0 ]; then
        echo "Expected >0 executed tests, got 0." >&2
        exit 1
    fi
    if [ "$FAILED" -ne 0 ]; then
        exit 1
    fi

    # Merge the shard profiles into the exact default.profdata and JSON paths
    # SwiftPM reports via `--show-codecov-path`, then drop the raw profiles.
    shopt -s nullglob
    PROFRAWS=("${CODECOV_DIR}"/*.profraw)
    shopt -u nullglob
    if [ "${#PROFRAWS[@]}" -gt 0 ]; then
        xcrun llvm-profdata merge -sparse "${PROFRAWS[@]}" -o "${CODECOV_DIR}/default.profdata"
        COV_ARGS=()
        if [ -x "$COMBINED_BUNDLE/Contents/MacOS/DishPackageTests" ]; then
            COV_ARGS=("$COMBINED_BUNDLE/Contents/MacOS/DishPackageTests")
        else
            shopt -s nullglob
            first=1
            for bundle in "$BIN_DIR"/*.xctest; do
                name="$(basename "$bundle" .xctest)"
                bin="$bundle/Contents/MacOS/$name"
                [ -x "$bin" ] || continue
                if [ "$first" -eq 1 ]; then
                    COV_ARGS+=("$bin")
                    first=0
                else
                    COV_ARGS+=(-object "$bin")
                fi
            done
            shopt -u nullglob
        fi
        if [ "${#COV_ARGS[@]}" -gt 0 ]; then
            xcrun llvm-cov export --format=text --skip-expansions --instr-profile="${CODECOV_DIR}/default.profdata" "${COV_ARGS[@]}" > "$CODECOV_JSON"
            if [ ! -s "$CODECOV_JSON" ]; then
                echo "Expected non-empty llvm-cov JSON at $CODECOV_JSON." >&2
                exit 1
            fi
            if [ ! -f scripts/coverage-ratchet.json ]; then
                echo "Missing scripts/coverage-ratchet.json." >&2
                exit 1
            fi
            echo "== LLVM coverage gate =="
            COV_SUMMARY_JSON="${CODECOV_DIR}/coverage-summary.json"
            COV_CMD=(
                python3 -B -I scripts/check_coverage.py
                --llvm-cov "$CODECOV_JSON"
                --ratchet scripts/coverage-ratchet.json
                --out-json "$COV_SUMMARY_JSON"
            )
            if [ -n "${DISH_COVERAGE_DIFF_BASE:-}" ]; then
                COV_CMD+=(--diff-base "$DISH_COVERAGE_DIFF_BASE")
            fi
            if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
                COV_CMD+=(--summary-md "$GITHUB_STEP_SUMMARY")
            fi
            "${COV_CMD[@]}"
        else
            echo "Expected >=1 coverage binary in $BIN_DIR, got 0." >&2
            exit 1
        fi
        rm -f "${PROFRAWS[@]}"
    else
        echo "Expected >0 .profraw coverage files, got 0." >&2
        exit 1
    fi
fi
