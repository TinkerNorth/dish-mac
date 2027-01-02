#!/usr/bin/env python3
# SPDX-License-Identifier: LGPL-3.0-or-later
# Copyright (C) 2026 Dish contributors.
"""Unit tests for scripts/generate_test_map.py."""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import generate_test_map as gtm  # noqa: E402


class GenerateTestMapTests(unittest.TestCase):
    def _seed_mini_repo(self, root: Path) -> tuple[Path, Path, Path]:
        (root / "Sources/Mini").mkdir(parents=True)
        (root / "Sources/Mini/Alpha.swift").write_text("public struct Alpha {}\n", encoding="utf-8")
        (root / "Sources/Mini/Alpha+Helpers.swift").write_text("extension Alpha {}\n", encoding="utf-8")
        (root / "Sources/Mini/Beta.swift").write_text("public struct Beta {}\n", encoding="utf-8")
        (root / "Sources/Mini/Hardware.swift").write_text("public struct Hardware {}\n", encoding="utf-8")
        (root / "Tests/MiniTests").mkdir(parents=True)
        (root / "Tests/MiniTests/AlphaTests.swift").write_text(
            "final class AlphaTests { func testOne() {} func testTwo() {} }\n", encoding="utf-8"
        )
        (root / "Tests/MiniTests/CompositeTests.swift").write_text(
            "final class CompositeTests { func testBeta() {} }\n", encoding="utf-8"
        )
        # Seed hot-path referenced files so validate_hot_paths succeeds
        (root / "Sources/DishBench").mkdir(parents=True)
        (root / "Sources/DishBench/BenchScenario.swift").write_text(
            "\n".join(f'name: "S{i}"' for i in range(1, 11)) + "\n", encoding="utf-8"
        )
        for hp in gtm.HOT_PATHS:
            for rel in hp["units"] + hp["lock_suites"] + hp["alloc_suites"] + [hp["guard"]]:
                p = root / rel
                p.parent.mkdir(parents=True, exist_ok=True)
                if not p.exists():
                    p.write_text("// stub\n", encoding="utf-8")

        enum_path = root / "scripts/test-enumeration.json"
        enum_path.parent.mkdir(parents=True, exist_ok=True)
        enum_path.write_text(
            json.dumps(
                {
                    "schema_version": 1,
                    "max_exemptions": 1,
                    "layers": [
                        {
                            "name": "Mini",
                            "source_dir": "Sources/Mini",
                            "extensions": [".swift"],
                            "test_dir": "Tests/MiniTests",
                            "tier": "tier0_pure_core",
                        }
                    ],
                    "suite_overrides": {
                        "Sources/Mini/Beta.swift": ["Tests/MiniTests/CompositeTests.swift"]
                    },
                    "exemptions": {
                        "Sources/Mini/Hardware.swift": "Hardware edge."
                    },
                }
            ),
            encoding="utf-8",
        )
        ratchet_path = root / "scripts/coverage-ratchet.json"
        ratchet_path.write_text(
            json.dumps(
                {
                    "tiers": {
                        "tier0_pure_core": {
                            "floors": {"line": 95.0, "region": 92.0, "function": 95.0}
                        }
                    }
                }
            ),
            encoding="utf-8",
        )
        out_path = root / "docs/TEST_MAP.md"
        return enum_path, ratchet_path, out_path

    def test_deterministic_generation_and_check_mode(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            enum_path, ratchet_path, out_path = self._seed_mini_repo(root)
            rc1 = gtm.main(["--repo-root", str(root), "--enumeration", str(enum_path), "--ratchet", str(ratchet_path), "--output", str(out_path)])
            self.assertEqual(rc1, 0)
            first = out_path.read_text(encoding="utf-8")
            self.assertIn("| `Sources/Mini/Alpha.swift` | `Tests/MiniTests/AlphaTests.swift` | 2 |", first)
            self.assertIn("| `Sources/Mini/Beta.swift` | `Tests/MiniTests/CompositeTests.swift` | 1 |", first)
            self.assertIn("Hardware edge.", first)
            self.assertNotIn("Alpha+Helpers.swift", first)
            self.assertEqual(
                gtm.main(["--repo-root", str(root), "--enumeration", str(enum_path), "--ratchet", str(ratchet_path), "--output", str(out_path), "--check"]),
                0,
            )
            out_path.write_text(first + "\nstale\n", encoding="utf-8")
            self.assertEqual(
                gtm.main(["--repo-root", str(root), "--enumeration", str(enum_path), "--ratchet", str(ratchet_path), "--output", str(out_path), "--check"]),
                1,
            )

    def test_unmapped_unit_and_exemption_growth_fail_loudly(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            enum_path, ratchet_path, _ = self._seed_mini_repo(root)
            (root / "Sources/Mini/Gamma.swift").write_text("public struct Gamma {}\n", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "Unmapped production unit: Sources/Mini/Gamma.swift"):
                gtm.build_test_map(root, enum_path, ratchet_path)

            cfg = json.loads(enum_path.read_text(encoding="utf-8"))
            cfg["exemptions"]["Sources/Mini/Gamma.swift"] = "Added without bumping ceiling."
            enum_path.write_text(json.dumps(cfg), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "exceeds shrink-only ceiling"):
                gtm.build_test_map(root, enum_path, ratchet_path)

    def test_stale_exemption_and_missing_override_fail_loudly(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            enum_path, ratchet_path, _ = self._seed_mini_repo(root)
            cfg = json.loads(enum_path.read_text(encoding="utf-8"))
            cfg["exemptions"]["Sources/Mini/Deleted.swift"] = "Old."
            cfg["max_exemptions"] = 2
            enum_path.write_text(json.dumps(cfg), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "Stale exemption entry"):
                gtm.build_test_map(root, enum_path, ratchet_path)

            cfg["exemptions"].pop("Sources/Mini/Deleted.swift")
            cfg["suite_overrides"]["Sources/Mini/Beta.swift"] = ["Tests/MiniTests/MissingTests.swift"]
            enum_path.write_text(json.dumps(cfg), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "missing test file"):
                gtm.build_test_map(root, enum_path, ratchet_path)

    def test_invalid_suite_overrides_empty_layer_and_strict_pins_fail_loudly(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            enum_path, ratchet_path, _ = self._seed_mini_repo(root)
            (root / "README.md").write_text("# readme\n", encoding="utf-8")
            (root / "Tests/MiniTests/Helper.swift").write_text("struct Helper {}\n", encoding="utf-8")

            for bad_override, pattern in (
                ("README.md", "inside Tests/"),
                ("Sources/Mini/Alpha.swift", "inside Tests/"),
                ("Tests/../README.md", "inside Tests/"),
                ("Tests/MiniTests/Helper.swift", "0 test methods"),
            ):
                cfg = json.loads(enum_path.read_text(encoding="utf-8"))
                cfg["suite_overrides"]["Sources/Mini/Beta.swift"] = [bad_override]
                enum_path.write_text(json.dumps(cfg), encoding="utf-8")
                with self.assertRaisesRegex(ValueError, pattern, msg=bad_override):
                    gtm.build_test_map(root, enum_path, ratchet_path)

            # Empty layer (0 units) must fail loudly.
            cfg = json.loads(enum_path.read_text(encoding="utf-8"))
            cfg["suite_overrides"]["Sources/Mini/Beta.swift"] = ["Tests/MiniTests/CompositeTests.swift"]
            (root / "Sources/Empty").mkdir(parents=True)
            cfg["layers"].append(
                {
                    "name": "Empty",
                    "source_dir": "Sources/Empty",
                    "extensions": [".swift"],
                    "test_dir": "Tests/MiniTests",
                    "tier": "tier0_pure_core",
                }
            )
            enum_path.write_text(json.dumps(cfg), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "discovered 0 production units"):
                gtm.build_test_map(root, enum_path, ratchet_path)

            # Strict repo pins reject missing layers and bumped max_exemptions.
            cfg["layers"] = cfg["layers"][:1]
            enum_path.write_text(json.dumps(cfg), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "Layer set mismatch"):
                gtm.build_test_map(root, enum_path, ratchet_path, strict_repo_pins=True)
            cfg["max_exemptions"] = gtm.PINNED_MAX_EXEMPTIONS + 1
            enum_path.write_text(json.dumps(cfg), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "exceeds pinned ceiling"):
                gtm.build_test_map(root, enum_path, ratchet_path, strict_repo_pins=True)

    def test_live_repo_test_map_is_valid(self) -> None:
        repo = Path(__file__).resolve().parent.parent
        md = gtm.build_test_map(
            repo,
            repo / "scripts/test-enumeration.json",
            repo / "scripts/coverage-ratchet.json",
            strict_repo_pins=True,
        )
        self.assertIn("## 2. Hot-Path Verification Matrix", md)
        self.assertIn("`DishCore`", md)
        self.assertIn("`DishAtomics`", md)
        self.assertIn("`S10`", md)


if __name__ == "__main__":
    unittest.main()
