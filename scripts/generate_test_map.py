#!/usr/bin/env python3
# SPDX-License-Identifier: LGPL-3.0-or-later
# Copyright (C) 2026 Dish contributors.
"""Deterministically generate (or --check) docs/TEST_MAP.md from repo truth. Stdlib only."""

from __future__ import annotations

import argparse
import json
import re
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any

TEST_FUNC_RE = re.compile(r"\bfunc\s+test[A-Za-z0-9_]*\s*\(")
BENCH_NAME_RE = re.compile(r'name:\s*"(S\d+)"')
PINNED_MAX_EXEMPTIONS = 21
REQUIRED_LAYERS = frozenset(
    {
        "DishCore",
        "DishKernel",
        "DishAtomics",
        "DishEngine",
        "DishCrashUpload",
        "Dish/Navigation",
        "Dish/UI/Mappers",
    }
)

HOT_PATHS: list[dict[str, Any]] = [
    {
        "path": "Satellite Input (`ThreadRole.input`)",
        "units": ["Sources/DishEngine/Input/PadFeed.swift", "Sources/DishEngine/Input/GamepadInputProcessor.swift", "Sources/DishEngine/Input/PadRecord.swift"],
        "lock_suites": ["Tests/DishEngineTests/LockLawTests.swift"],
        "alloc_suites": ["Tests/DishEngineTests/HotPathAllocationTests.swift"],
        "bench": ["S1", "S2", "S3", "S4", "S5", "S8"],
        "guard": "Tests/ArchitectureTests/HotPathGuardTests.swift",
        "lanes": "`LOCK_STATS`, `Build, test, lint, format`, `Measure`, `Compare with the merge base`",
    },
    {
        "path": "Direct HID Input (`ThreadRole.hidReader`: SwitchPro / Steam / XUSB)",
        "units": ["Sources/DishEngine/Input/DirectPadReaders.swift", "Sources/DishEngine/Input/HidPadLane.swift", "Sources/DishEngine/Input/XusbPadReader.swift"],
        "lock_suites": ["Tests/DishEngineTests/LockLawTests.swift"],
        "alloc_suites": ["Tests/DishEngineTests/HotPathAllocationTests.swift"],
        "bench": ["S6", "S8"],
        "guard": "Tests/ArchitectureTests/HotPathGuardTests.swift",
        "lanes": "`LOCK_STATS`, `Build, test, lint, format`, `Measure`, `Compare with the merge base`",
    },
    {
        "path": "Satellite UDP Send / Receive / Feedback (`send`, `receive`, `feedback`, `heartbeat`)",
        "units": ["Sources/DishEngine/Network/SatelliteClient+IO.swift", "Sources/DishEngine/Network/SendGate.swift", "Sources/DishEngine/Input/PadFeedback.swift"],
        "lock_suites": ["Tests/DishEngineTests/LockLawTests.swift", "Tests/DishEngineTests/TrackedLockStatsTests.swift"],
        "alloc_suites": ["Tests/DishEngineTests/HotPathAllocationTests.swift"],
        "bench": ["S1", "S2", "S3", "S4", "S5", "S8"],
        "guard": "Tests/ArchitectureTests/HotPathGuardTests.swift",
        "lanes": "`LOCK_STATS`, `Build, test, lint, format`, `Measure`, `Compare with the merge base`",
    },
    {
        "path": "Controller Audio Decode / Playout & Mic Capture (`audioDecode`, `micCapture`)",
        "units": ["Sources/DishEngine/Audio/AudioLanes.swift", "Sources/DishEngine/Audio/AudioUnits.swift", "Sources/DishEngine/Audio/OpusCodec.swift"],
        "lock_suites": ["Tests/DishEngineTests/AudioLockLawTests.swift"],
        "alloc_suites": ["Tests/DishEngineTests/HotPathAllocationTests.swift", "Tests/DishEngineTests/Round3HotPathAllocationTests.swift"],
        "bench": ["S5", "S8"],
        "guard": "Tests/ArchitectureTests/HotPathGuardTests.swift",
        "lanes": "`LOCK_STATS`, `Build, test, lint, format`, `Measure`",
    },
    {
        "path": "Screen Media UDP Receive, FEC Reassembly & Telemetry (`mediaReceive`)",
        "units": ["Sources/DishEngine/Screen/MediaUdpSocket.swift", "Sources/DishEngine/Screen/ScreenMediaSession+Wire.swift", "Sources/DishEngine/Screen/SimdFrameReassembler.swift", "Sources/DishEngine/Screen/FrameSlabPool.swift"],
        "lock_suites": ["Tests/DishEngineTests/ScreenLockLawTests.swift"],
        "alloc_suites": ["Tests/DishEngineTests/HotPathAllocationTests.swift", "Tests/DishEngineTests/Round3HotPathAllocationTests.swift"],
        "bench": [],
        "guard": "Tests/ArchitectureTests/HotPathGuardTests.swift",
        "lanes": "`LOCK_STATS`, `Build, test, lint, format`",
    },
    {
        "path": "Screen Audio Decode, Surround Remap / BS.775 Fold-Down & Output (`ScreenAudioRing`)",
        "units": ["Sources/DishEngine/Screen/ScreenAudioPlayer+Decode.swift", "Sources/DishEngine/Screen/ScreenAudioRing.swift", "Sources/DishEngine/Screen/ScreenOpusDecoder.swift", "Sources/DishCore/Screen/AudioChannelLayoutMath.swift"],
        "lock_suites": ["Tests/DishEngineTests/ScreenLockLawTests.swift"],
        "alloc_suites": ["Tests/DishEngineTests/HotPathAllocationTests.swift", "Tests/DishEngineTests/Round3HotPathAllocationTests.swift"],
        "bench": [],
        "guard": "Tests/ArchitectureTests/HotPathGuardTests.swift",
        "lanes": "`LOCK_STATS`, `Build, test, lint, format`",
    },
    {
        "path": "Screen Video Decode & Render (`VideoToolboxDecoder`, `ScreenRenderThread`, `PictureRenderCore`)",
        "units": ["Sources/DishEngine/Screen/VideoToolboxDecoder.swift", "Sources/DishEngine/Screen/ScreenFrameMailbox.swift", "Sources/DishEngine/Screen/ScreenRenderThread.swift", "Sources/Dish/Services/PictureRenderCore.swift"],
        "lock_suites": ["Tests/DishEngineTests/ScreenLockLawTests.swift"],
        "alloc_suites": ["Tests/DishEngineTests/HotPathAllocationTests.swift"],
        "bench": [],
        "guard": "Tests/ArchitectureTests/HotPathGuardTests.swift",
        "lanes": "`LOCK_STATS`, `Build, test, lint, format`",
    },
    {
        "path": "Moonlight Input, Control, Video & Audio (`moonlightUdp`, `input`, `send`, `feedback`)",
        "units": ["Sources/DishEngine/Moonlight/MoonlightUdp.swift", "Sources/DishEngine/Moonlight/MoonlightOutboundRing.swift", "Sources/DishEngine/Moonlight/MoonlightVideoReceiver.swift", "Sources/DishEngine/Moonlight/MoonlightAudioReceiver.swift"],
        "lock_suites": ["Tests/DishEngineTests/LockLawTests.swift", "Tests/DishEngineTests/Moonlight/MoonlightControlSessionLockTests.swift"],
        "alloc_suites": ["Tests/DishEngineTests/HotPathAllocationTests.swift"],
        "bench": ["S7", "S9", "S10"],
        "guard": "Tests/ArchitectureTests/HotPathGuardTests.swift",
        "lanes": "`LOCK_STATS`, `Build, test, lint, format`, `Measure`, `Compare with the merge base`",
    },
]


@dataclass
class UnitRow:
    unit: str
    suites: list[str]
    test_count: int
    exemption: str


def count_test_cases(path: Path, cache: dict[Path, int]) -> int:
    if path not in cache:
        cache[path] = len(TEST_FUNC_RE.findall(path.read_text(encoding="utf-8", errors="replace")))
    return cache[path]


def discover_units(repo_root: Path, layer: dict[str, Any]) -> list[str]:
    src = repo_root / layer["source_dir"]
    exts = set(layer["extensions"])
    if not src.exists():
        raise ValueError(f"Layer '{layer['name']}' source_dir does not exist: {layer['source_dir']}")
    return sorted(
        p.relative_to(repo_root).as_posix()
        for p in src.rglob("*")
        if p.is_file() and p.suffix in exts and "+" not in p.stem
    )


def discover_test_files(repo_root: Path, test_dir: str) -> list[str]:
    tp = repo_root / test_dir
    if not tp.exists():
        return []
    return sorted(p.relative_to(repo_root).as_posix() for p in tp.rglob("*.swift") if p.is_file())


def format_floors(tier_cfg: dict[str, Any]) -> str:
    floors = tier_cfg.get("floors", {})
    parts = []
    for key, label in (("line", "L"), ("region", "R"), ("function", "F"), ("branch", "Br"), ("mcdc", "MC/DC")):
        if key in floors:
            parts.append(f"{label} >= {floors[key]:.1f}%")
    return ", ".join(parts) if parts else "-"


def validate_hot_paths(repo_root: Path) -> set[str]:
    bench_file = repo_root / "Sources/DishBench/BenchScenario.swift"
    scenarios = set(BENCH_NAME_RE.findall(bench_file.read_text(encoding="utf-8"))) if bench_file.exists() else set()
    for row in HOT_PATHS:
        for rel in row["units"] + row["lock_suites"] + row["alloc_suites"] + [row["guard"]]:
            if not (repo_root / rel).exists():
                raise ValueError(f"Hot-path table references missing file: {rel}")
        for s in row["bench"]:
            if scenarios and s not in scenarios:
                raise ValueError(f"Hot-path table references unknown bench scenario: {s}")
    return scenarios


def validate_override_suite(repo_root: Path, unit: str, rel: str, count_cache: dict[Path, int]) -> None:
    posix = rel.replace("\\", "/")
    parts = Path(posix).parts
    if not posix.startswith("Tests/") or ".." in parts or not posix.endswith(".swift"):
        raise ValueError(f"suite_overrides for {unit} must point to a .swift file inside Tests/: {rel}")
    tests_root = (repo_root / "Tests").resolve()
    target = (repo_root / posix).resolve()
    if not target.is_relative_to(tests_root):
        raise ValueError(f"suite_overrides for {unit} escapes Tests/: {rel}")
    if not target.is_file():
        raise ValueError(f"suite_overrides references missing test file for {unit}: {rel}")
    if count_test_cases(target, count_cache) < 1:
        raise ValueError(f"suite_overrides for {unit} references file with 0 test methods: {rel}")


def build_test_map(repo_root: Path, enum_path: Path, ratchet_path: Path, *, strict_repo_pins: bool = False) -> str:
    enum_cfg = json.loads(enum_path.read_text(encoding="utf-8"))
    ratchet_cfg = json.loads(ratchet_path.read_text(encoding="utf-8"))
    overrides: dict[str, list[str]] = enum_cfg.get("suite_overrides", {})
    exemptions: dict[str, str] = enum_cfg.get("exemptions", {})
    max_exemptions = int(enum_cfg.get("max_exemptions", 0))

    if strict_repo_pins:
        if max_exemptions > PINNED_MAX_EXEMPTIONS:
            raise ValueError(f"Config max_exemptions {max_exemptions} exceeds pinned ceiling {PINNED_MAX_EXEMPTIONS}")
        actual_layers = {layer["name"] for layer in enum_cfg.get("layers", [])}
        if actual_layers != REQUIRED_LAYERS:
            missing = sorted(REQUIRED_LAYERS - actual_layers)
            extra = sorted(actual_layers - REQUIRED_LAYERS)
            raise ValueError(f"Layer set mismatch: missing={missing}, unexpected={extra}")

    if len(exemptions) > max_exemptions:
        raise ValueError(f"Exemption count {len(exemptions)} exceeds shrink-only ceiling {max_exemptions}")

    bench_scenarios = validate_hot_paths(repo_root)
    count_cache: dict[Path, int] = {}
    all_units: set[str] = set()
    layer_rows: list[tuple[dict[str, Any], list[UnitRow], str, int, int]] = []

    for layer in enum_cfg.get("layers", []):
        units = discover_units(repo_root, layer)
        if not units:
            raise ValueError(f"Layer '{layer['name']}' discovered 0 production units")
        all_units.update(units)
        tfiles = discover_test_files(repo_root, layer["test_dir"])
        tier_cfg = ratchet_cfg["tiers"][layer["tier"]]
        floor_text = format_floors(tier_cfg)
        rows: list[UnitRow] = []
        unique_suites: set[str] = set()

        for unit in units:
            stem = Path(unit).stem
            auto = [t for t in tfiles if Path(t).stem in (f"{stem}Tests", f"{stem}PropertyTests", f"{stem}UnitTests")]
            explicit = overrides.get(unit, [])
            for t in explicit:
                validate_override_suite(repo_root, unit, t, count_cache)
            suites = sorted(set(auto + explicit))
            ex = exemptions.get(unit, "").strip()
            if unit in exemptions and not ex:
                raise ValueError(f"Blank exemption reason for {unit}")
            if suites and unit in exemptions:
                raise ValueError(f"Unit {unit} has both mapped suites and an exemption")
            if not suites and not ex:
                raise ValueError(f"Unmapped production unit: {unit}")
            unique_suites.update(suites)
            tcount = sum(count_test_cases(repo_root / s, count_cache) for s in suites)
            rows.append(UnitRow(unit=unit, suites=suites, test_count=tcount, exemption=ex))

        unique_test_cases = sum(count_test_cases(repo_root / s, count_cache) for s in sorted(unique_suites))
        layer_rows.append((layer, rows, floor_text, len(unique_suites), unique_test_cases))

    for key in sorted(overrides):
        if key not in all_units:
            raise ValueError(f"Stale suite_overrides entry (not an enumerated unit): {key}")
    for key in sorted(exemptions):
        if key not in all_units:
            raise ValueError(f"Stale exemption entry (not an enumerated unit): {key}")

    lines: list[str] = [
        "# Test Map & Hot-Path Verification Matrix (`dish-mac`)",
        "",
        "<!-- Generated by scripts/generate_test_map.py. Do not edit by hand. -->",
        "<!-- Regenerate: python3 scripts/generate_test_map.py -->",
        "<!-- CI drift gate: python3 scripts/generate_test_map.py --check -->",
        "",
        "This document is deterministically generated from `scripts/test-enumeration.json`,",
        "`scripts/coverage-ratchet.json`, `Sources/`, `Tests/`, and `Sources/DishBench/BenchScenario.swift`.",
        "Measured coverage percentages for each run are published in that CI run's job summary.",
        "",
        "## 1. Layer Summary",
        "",
        "| Layer | Coverage Tier | Units | Mapped | Exempt | Unique Suites | Test Cases | Locked Floors |",
        "| :--- | :--- | ---: | ---: | ---: | ---: | ---: | :--- |",
    ]

    tot_units = tot_mapped = tot_exempt = 0
    all_unique_suites: set[str] = set()
    for layer, rows, floor_text, suite_cnt, case_cnt in layer_rows:
        mapped = sum(1 for r in rows if r.suites)
        exempt = sum(1 for r in rows if r.exemption)
        tot_units += len(rows)
        tot_mapped += mapped
        tot_exempt += exempt
        for r in rows:
            all_unique_suites.update(r.suites)
        lines.append(
            f"| `{layer['name']}` | `{layer['tier']}` | {len(rows)} | {mapped} | {exempt} | {suite_cnt} | {case_cnt} | {floor_text} |"
        )
    tot_cases = sum(count_test_cases(repo_root / s, count_cache) for s in sorted(all_unique_suites))
    lines.append(
        f"| **Total** | - | **{tot_units}** | **{tot_mapped}** | **{tot_exempt}** | **{len(all_unique_suites)}** | **{tot_cases}** | - |"
    )

    lines += [
        "",
        "## 2. Hot-Path Verification Matrix",
        "",
        f"Bench scenarios validated against `Sources/DishBench/BenchScenario.swift` ({len(bench_scenarios)} streams: {', '.join(sorted(bench_scenarios, key=lambda s: int(s[1:])))}).",
        "",
        "| Hot Path & ThreadRole | Production Units | Lock Law Suite(s) | Allocation Law Suite(s) | Bench Stream(s) | Static Guard | CI / Sanitizer Lanes |",
        "| :--- | :--- | :--- | :--- | :--- | :--- | :--- |",
    ]
    for hp in HOT_PATHS:
        units_s = ", ".join(f"`{Path(u).name}`" for u in hp["units"])
        locks_s = ", ".join(f"`{Path(s).name}`" for s in hp["lock_suites"])
        allocs_s = ", ".join(f"`{Path(s).name}`" for s in hp["alloc_suites"])
        bench_s = ", ".join(f"`{b}`" for b in hp["bench"]) if hp["bench"] else "N/A (media/render)"
        guard_s = f"`{Path(hp['guard']).name}`"
        lines.append(f"| {hp['path']} | {units_s} | {locks_s} | {allocs_s} | {bench_s} | {guard_s} | {hp['lanes']} |")

    lines += [
        "",
        "## 3. Per-Layer Unit Enumeration",
        "",
        f"Shrink-only exemption budget: **{len(exemptions)} / {max_exemptions}** (enforced by `Tests/ArchitectureTests/TestEnumerationTests.swift`).",
    ]

    for layer, rows, floor_text, _, _ in layer_rows:
        lines += [
            "",
            f"### {layer['name']} (`{layer['source_dir']}`)",
            "",
            "| Unit | Suite(s) | Tests | Tier Floor | Exemption |",
            "| :--- | :--- | ---: | :--- | :--- |",
        ]
        for r in rows:
            suites_s = ", ".join(f"`{s}`" for s in r.suites) if r.suites else "-"
            ex_s = r.exemption.replace("|", "\\|") if r.exemption else "-"
            lines.append(f"| `{r.unit}` | {suites_s} | {r.test_count} | {floor_text} | {ex_s} |")

    return "\n".join(lines) + "\n"


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Generate or verify docs/TEST_MAP.md.")
    ap.add_argument("--repo-root", type=Path, default=Path("."))
    ap.add_argument("--enumeration", type=Path, default=None)
    ap.add_argument("--ratchet", type=Path, default=None)
    ap.add_argument("--output", type=Path, default=None)
    ap.add_argument("--check", action="store_true", help="Exit non-zero if docs/TEST_MAP.md is out of date.")
    args = ap.parse_args(argv)

    root = args.repo_root.resolve()
    enum_path = args.enumeration or (root / "scripts/test-enumeration.json")
    ratchet_path = args.ratchet or (root / "scripts/coverage-ratchet.json")
    out_path = args.output or (root / "docs/TEST_MAP.md")

    use_pins = args.enumeration is None
    content = build_test_map(root, enum_path, ratchet_path, strict_repo_pins=use_pins)
    if args.check:
        if not out_path.exists():
            print(f"TEST_MAP.md missing at {out_path}; run: python3 scripts/generate_test_map.py", file=sys.stderr)
            return 1
        existing = out_path.read_text(encoding="utf-8").replace("\r\n", "\n")
        if existing != content:
            print("docs/TEST_MAP.md is stale. Run: python3 scripts/generate_test_map.py", file=sys.stderr)
            return 1
        print(f"docs/TEST_MAP.md is up to date ({len(content.splitlines())} lines).")
        return 0

    out_path.parent.mkdir(parents=True, exist_ok=True)
    with out_path.open("w", encoding="utf-8", newline="\n") as fh:
        fh.write(content)
    print(f"Wrote {out_path} ({len(content.splitlines())} lines).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
