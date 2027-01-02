#!/usr/bin/env python3
# SPDX-License-Identifier: LGPL-3.0-or-later
# Copyright (C) 2026 Dish contributors.
"""Unit tests for scripts/check_coverage.py."""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import check_coverage as cov  # noqa: E402


def make_file_entry(
    filename: str,
    lines: tuple[int, int],
    regions: tuple[int, int],
    functions: tuple[int, int],
    branches: tuple[int, int] = (0, 0),
    mcdc: tuple[int, int] = (0, 0),
    segments: list[list[object]] | None = None,
) -> dict[str, object]:
    return {
        "filename": filename,
        "summary": {
            "lines": {"covered": lines[0], "count": lines[1]},
            "regions": {"covered": regions[0], "count": regions[1]},
            "functions": {"covered": functions[0], "count": functions[1]},
            "branches": {"covered": branches[0], "count": branches[1]},
            "mcdc": {"covered": mcdc[0], "count": mcdc[1]},
        },
        "segments": segments or [],
    }


def sample_ratchet() -> dict[str, object]:
    return {
        "schema_version": 1,
        "hysteresis_pct": 0.25,
        "min_diff_lines_for_gate": 4,
        "auto_ratchet_nudge_delta_pct": 1.0,
        "max_coverage_exclusions": 0,
        "exclude_patterns": [
            "^Sources/DishTokens/",
            "^Sources/DishBench/",
            "^Tests/",
            "^\\.build/",
        ],
        "path_guards": {
            "Sources/DishCore/": ["line", "region", "function"],
            "Sources/DishAtomics/": ["line", "region", "function", "branch", "mcdc"],
            "Sources/DishEngine/": ["line", "region", "function"],
            "Sources/Dish/": ["line", "region", "function"],
        },
        "tiers": {
            "tier0_pure_core": {
                "include": ["^Sources/DishCore/", "^Sources/DishAtomics/"],
                "exclude": [],
                "floors": {"line": 90.0, "region": 88.0, "function": 90.0, "branch": 85.0, "mcdc": 75.0},
                "north_star": {"line": 95.0, "region": 92.0, "function": 95.0, "branch": 90.0, "mcdc": 80.0},
                "diff_floors": {"line": 90.0, "region": 88.0},
            },
            "tier1_domain_engine": {
                "include": ["^Sources/DishEngine/"],
                "exclude": [],
                "floors": {"line": 80.0, "region": 76.0, "function": 80.0},
                "north_star": {"line": 90.0, "region": 85.0, "function": 90.0},
                "diff_floors": {"line": 80.0, "region": 76.0},
            },
            "tier2_ui_logic": {
                "include": ["^Sources/Dish/Navigation/", "^Sources/Dish/UI/Mappers/"],
                "exclude": [],
                "floors": {"line": 75.0, "region": 70.0},
                "north_star": {"line": 85.0, "region": 80.0},
                "diff_floors": {"line": 75.0, "region": 68.0},
            },
            "tier3_platform_glue": {
                "include": ["^Sources/Dish/"],
                "exclude": [],
                "floors": {"line": 20.0},
                "north_star": {"line": 45.0},
                "diff_floors": {},
            },
        },
    }


def sample_llvm_files(root: Path) -> list[cov.FileCoverage]:
    raw = {
        "data": [
            {
                "files": [
                    make_file_entry(
                        f"{root.as_posix()}/Sources/DishCore/Wire.swift",
                        lines=(95, 100),
                        regions=(92, 100),
                        functions=(19, 20),
                        segments=[
                            [10, 1, 5, True, True, False],
                            [11, 1, 5, True, True, False],
                            [12, 1, 5, True, True, False],
                            [13, 1, 5, True, True, False],
                            [14, 1, 0, True, True, False],
                        ],
                    ),
                    make_file_entry(
                        f"{root.as_posix()}/Sources/DishAtomics/DishAtomics.c",
                        lines=(48, 50),
                        regions=(46, 50),
                        functions=(10, 10),
                        branches=(18, 20),
                        mcdc=(16, 20),
                    ),
                    make_file_entry(
                        f"{root.as_posix()}/Sources/DishEngine/Engine.swift",
                        lines=(82, 100),
                        regions=(78, 100),
                        functions=(17, 20),
                    ),
                    make_file_entry(
                        f"{root.as_posix()}/Sources/Dish/Navigation/NavigationMachine.swift",
                        lines=(40, 50),
                        regions=(38, 50),
                        functions=(9, 10),
                    ),
                    make_file_entry(
                        f"{root.as_posix()}/Sources/Dish/UI/Pages/HomePage.swift",
                        lines=(15, 50),
                        regions=(12, 50),
                        functions=(4, 10),
                    ),
                    make_file_entry(
                        f"{root.as_posix()}/Sources/DishTokens/DishTokens.swift",
                        lines=(0, 100),
                        regions=(0, 100),
                        functions=(0, 10),
                    ),
                    make_file_entry(
                        f"{root.as_posix()}/Tests/DishCoreTests/WireTests.swift",
                        lines=(10, 10),
                        regions=(10, 10),
                        functions=(2, 2),
                    ),
                ]
            }
        ]
    }
    json_path = root / "cov.json"
    json_path.write_text(json.dumps(raw), encoding="utf-8")
    return cov.load_llvm_cov(json_path, root)


class CheckCoverageTests(unittest.TestCase):
    def test_passing_tiers_and_bootstrap_floors(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "Sources" / "DishCore").mkdir(parents=True)
            (root / "Sources" / "DishCore" / "Wire.swift").write_text("let x = 1\n", encoding="utf-8")
            files = sample_llvm_files(root)
            ratchet = sample_ratchet()
            report = cov.evaluate(files, ratchet, root)
            self.assertTrue(report["ok"], report["errors"])
            self.assertEqual(report["tiers"]["tier0_pure_core"]["metrics"]["branch"]["pct"], 90.0)
            self.assertEqual(report["tiers"]["tier0_pure_core"]["metrics"]["mcdc"]["pct"], 80.0)
            boot = cov.bootstrap_ratchet(report, ratchet)
            # tier0 line = (95+48)/150 = 95.33% -> -0.5 = 94.83 -> floor_0.5 = 94.5
            self.assertEqual(boot["tiers"]["tier0_pure_core"]["floors"]["line"], 94.5)
            md = cov.render_markdown(report)
            self.assertIn("tier0_pure_core", md)
            self.assertIn("MCDC", md)

    def test_unclassified_first_party_file_fails_loudly(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            files = sample_llvm_files(root)
            files.append(
                cov.FileCoverage(
                    path="Sources/NewModule/Secret.swift",
                    metrics={
                        "line": cov.Counts(10, 10),
                        "region": cov.Counts(10, 10),
                        "function": cov.Counts(1, 1),
                        "branch": cov.Counts(0, 0),
                        "mcdc": cov.Counts(0, 0),
                    },
                )
            )
            report = cov.evaluate(files, sample_ratchet(), root)
            self.assertFalse(report["ok"])
            self.assertTrue(any("Unclassified" in e and "Sources/NewModule/Secret.swift" in e for e in report["errors"]))

    def test_path_guard_fails_on_missing_mcdc_or_omitted_target(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            files = sample_llvm_files(root)
            for fc in files:
                if fc.path == "Sources/DishAtomics/DishAtomics.c":
                    fc.metrics["mcdc"] = cov.Counts(0, 0)
            report = cov.evaluate(files, sample_ratchet(), root)
            self.assertFalse(report["ok"])
            self.assertTrue(any("mcdc.count == 0" in e for e in report["errors"]))

    def test_hysteresis_applies_only_when_net_lines_deleted(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            files = sample_llvm_files(root)
            ratchet = sample_ratchet()
            # Engine line is 82.0%; set floor to 82.2% (within 0.25% hysteresis).
            ratchet["tiers"]["tier1_domain_engine"]["floors"]["line"] = 82.2
            fail_no_del = cov.evaluate(files, ratchet, root, changed_lines={}, net_deleted={})
            self.assertFalse(fail_no_del["ok"])

            # Net-addition PR with one shrinking hunk (+49 net lines) must NOT unlock hysteresis.
            mixed_add_diff = (
                "diff --git a/Sources/DishEngine/Engine.swift b/Sources/DishEngine/Engine.swift\n"
                "--- a/Sources/DishEngine/Engine.swift\n"
                "+++ b/Sources/DishEngine/Engine.swift\n"
                "@@ -1,2 +1,1 @@\n"
                "@@ -10,0 +10,50 @@\n"
            )
            ch_add, del_add = cov.parse_unified_diff(mixed_add_diff)
            self.assertEqual(del_add["Sources/DishEngine/Engine.swift"], -49)
            fail_net_add = cov.evaluate(files, ratchet, root, changed_lines=ch_add, net_deleted=del_add)
            self.assertFalse(fail_net_add["ok"])

            # Whole-file deletion (+++ /dev/null) in tier1 DOES unlock delete-only hysteresis.
            whole_del_diff = (
                "diff --git a/Sources/DishEngine/DeletedFile.swift b/Sources/DishEngine/DeletedFile.swift\n"
                "--- a/Sources/DishEngine/DeletedFile.swift\n"
                "+++ /dev/null\n"
                "@@ -1,50 +0,0 @@\n"
            )
            ch_wdel, del_wdel = cov.parse_unified_diff(whole_del_diff)
            self.assertEqual(ch_wdel, {})
            self.assertEqual(del_wdel, {"Sources/DishEngine/DeletedFile.swift": 50})
            pass_whole_del = cov.evaluate(files, ratchet, root, changed_lines=ch_wdel, net_deleted=del_wdel)
            self.assertTrue(pass_whole_del["ok"], pass_whole_del["errors"])

            # Whole-file deletion (-20) combined with larger addition (+35) in same tier -> net +15 -> NO hysteresis.
            del_plus_big_add = (
                "diff --git a/Sources/DishEngine/Old.swift b/Sources/DishEngine/Old.swift\n"
                "--- a/Sources/DishEngine/Old.swift\n"
                "+++ /dev/null\n"
                "@@ -1,20 +0,0 @@\n"
                "diff --git a/Sources/DishEngine/New.swift b/Sources/DishEngine/New.swift\n"
                "--- /dev/null\n"
                "+++ b/Sources/DishEngine/New.swift\n"
                "@@ -0,0 +1,35 @@\n"
            )
            ch_mix, del_mix = cov.parse_unified_diff(del_plus_big_add)
            self.assertEqual(del_mix["Sources/DishEngine/Old.swift"], 20)
            self.assertEqual(del_mix["Sources/DishEngine/New.swift"], -35)
            fail_mix = cov.evaluate(files, ratchet, root, changed_lines=ch_mix, net_deleted=del_mix)
            self.assertFalse(fail_mix["ok"])

            # Pure net-shrinking edit unlocks hysteresis.
            pass_with_del = cov.evaluate(
                files,
                ratchet,
                root,
                changed_lines={},
                net_deleted={"Sources/DishEngine/Engine.swift": 5},
            )
            self.assertTrue(pass_with_del["ok"], pass_with_del["errors"])

    def test_pr_diff_coverage_enforces_tier_diff_floors(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            files = sample_llvm_files(root)
            ratchet = sample_ratchet()
            # Lines 10..14: 4 covered, 1 uncovered -> 80% < 90% tier0 diff floor.
            diff_text = (
                "+++ b/Sources/DishCore/Wire.swift\n"
                "@@ -1,0 +10,5 @@\n"
            )
            changed, deleted = cov.parse_unified_diff(diff_text)
            fail_rep = cov.evaluate(files, ratchet, root, changed_lines=changed, net_deleted=deleted)
            self.assertFalse(fail_rep["ok"])
            self.assertTrue(any("PR diff coverage for 'tier0_pure_core'" in e for e in fail_rep["errors"]))

            # Only lines 10..13 (4/4 = 100%) -> passes.
            changed_ok, deleted_ok = cov.parse_unified_diff("+++ b/Sources/DishCore/Wire.swift\n@@ -1,0 +10,4 @@\n")
            pass_rep = cov.evaluate(files, ratchet, root, changed_lines=changed_ok, net_deleted=deleted_ok)
            self.assertTrue(pass_rep["ok"], pass_rep["errors"])

            # Only 2 changed lines (< min_diff_lines_for_gate=4), even if 1 uncovered -> skipped cleanly.
            changed_small, deleted_small = cov.parse_unified_diff("+++ b/Sources/DishCore/Wire.swift\n@@ -1,0 +13,2 @@\n")
            small_rep = cov.evaluate(files, ratchet, root, changed_lines=changed_small, net_deleted=deleted_small)
            self.assertTrue(small_rep["ok"], small_rep["errors"])

    def test_anti_gaming_exclusion_scanner_catches_all_markers(self) -> None:
        markers = [
            "// LCOV_EXCL_START",
            "// GCOVR_EXCL_LINE",
            "// llvm-cov-excl",
            "// coverage:disable",
            "@CoverageIgnore",
            "[ExcludeFromCodeCoverage]",
        ]
        for marker in markers:
            with tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                src = root / "Sources" / "DishCore"
                src.mkdir(parents=True)
                (src / "Bad.swift").write_text(f"func f() {{ {marker} }}\n", encoding="utf-8")
                files = sample_llvm_files(root)
                report = cov.evaluate(files, sample_ratchet(), root)
                self.assertFalse(report["ok"], f"marker not caught: {marker}")
                self.assertTrue(any("Coverage exclusion comments" in e for e in report["errors"]))

    def test_cli_outputs_summary_json_and_nonzero_on_failure(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sample_llvm_files(root)
            ratchet_path = root / "ratchet.json"
            ratchet = sample_ratchet()
            ratchet_path.write_text(json.dumps(ratchet), encoding="utf-8")
            md_path = root / "summary.md"
            out_json = root / "out" / "cov-summary.json"
            rc = cov.main([
                "--llvm-cov", str(root / "cov.json"),
                "--ratchet", str(ratchet_path),
                "--repo-root", str(root),
                "--summary-md", str(md_path),
                "--out-json", str(out_json),
            ])
            self.assertEqual(rc, 0)
            self.assertTrue(md_path.exists() and "tier0_pure_core" in md_path.read_text(encoding="utf-8"))
            summary = json.loads(out_json.read_text(encoding="utf-8"))
            self.assertTrue(summary["ok"])
            self.assertIn("Sources/DishCore/Wire.swift", summary["files"])

            ratchet["tiers"]["tier0_pure_core"]["floors"]["line"] = 99.5
            ratchet_path.write_text(json.dumps(ratchet), encoding="utf-8")
            rc_fail = cov.main([
                "--llvm-cov", str(root / "cov.json"),
                "--ratchet", str(ratchet_path),
                "--repo-root", str(root),
            ])
            self.assertEqual(rc_fail, 1)


if __name__ == "__main__":
    unittest.main()
