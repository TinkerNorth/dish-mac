#!/usr/bin/env python3
# SPDX-License-Identifier: LGPL-3.0-or-later
# Copyright (C) 2026 Dish contributors.
"""CI-blocking LLVM coverage gate (Swift Line/Region/Function + C Branch/MC/DC). Stdlib only."""

from __future__ import annotations

import argparse, json, math, re, subprocess, sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

METRICS = ("line", "region", "function", "branch", "mcdc")
SUMMARY_KEY = {"line": "lines", "region": "regions", "function": "functions", "branch": "branches", "mcdc": "mcdc"}
EXCLUSION_RE = re.compile(
    r"(?:LCOV_EXCL|GCOVR_EXCL|llvm-cov-excl|coverage\s*:\s*(?:disable|ignore)|@CoverageIgnore|ExcludeFromCodeCoverage)",
    re.IGNORECASE,
)
HUNK_RE = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")
SOURCE_EXTS = {".swift", ".c", ".h"}


@dataclass
class Counts:
    covered: int = 0
    count: int = 0

    def add(self, covered: int, count: int) -> None:
        self.covered += covered
        self.count += count

    @property
    def pct(self) -> float:
        return (self.covered / self.count * 100.0) if self.count > 0 else 0.0

    def as_dict(self) -> dict[str, Any]:
        return {"covered": self.covered, "count": self.count, "pct": round(self.pct, 2)}


@dataclass
class FileCoverage:
    path: str
    metrics: dict[str, Counts]
    segments: list[list[Any]] = field(default_factory=list)


def round_down_half(value: float) -> float:
    return math.floor(max(0.0, value) * 2.0) / 2.0


def normalize_path(raw: str, repo_root: Path) -> str:
    posix = raw.replace("\\", "/")
    root = repo_root.resolve().as_posix().rstrip("/") + "/"
    for prefix in (root, "/private" + root):
        if posix.startswith(prefix):
            return posix[len(prefix):]
    for marker in ("/Sources/", "/Tests/", "/.build/"):
        if (idx := posix.find(marker)) >= 0:
            return posix[idx + 1:]
    return posix.lstrip("./")


def compile_res(patterns: list[str]) -> list[re.Pattern[str]]:
    return [re.compile(p) for p in patterns]


def matches_any(path: str, patterns: list[re.Pattern[str]]) -> bool:
    return any(p.search(path) for p in patterns)


def load_llvm_cov(path: Path, repo_root: Path) -> list[FileCoverage]:
    data = json.loads(path.read_text(encoding="utf-8")).get("data") or []
    if not data:
        raise ValueError("llvm-cov JSON has empty 'data' array")
    by_path: dict[str, FileCoverage] = {}
    for entry in data:
        for fobj in entry.get("files") or []:
            rel, sec, segs = normalize_path(fobj["filename"], repo_root), fobj.get("summary") or {}, fobj.get("segments") or []
            metrics = {m: Counts(int((sec.get(k) or {}).get("covered", 0)), int((sec.get(k) or {}).get("count", 0))) for m, k in SUMMARY_KEY.items()}
            if rel in by_path:
                for m in METRICS:
                    by_path[rel].metrics[m].add(metrics[m].covered, metrics[m].count)
                by_path[rel].segments.extend(segs)
            else:
                by_path[rel] = FileCoverage(path=rel, metrics=metrics, segments=segs)
    return [by_path[k] for k in sorted(by_path)]


def compile_tiers(ratchet: dict[str, Any]) -> tuple[list[re.Pattern[str]], dict[str, tuple[list[re.Pattern[str]], list[re.Pattern[str]]]]]:
    excludes = compile_res(ratchet.get("exclude_patterns", []))
    tiers = {n: (compile_res(c.get("include", [])), compile_res(c.get("exclude", []))) for n, c in ratchet.get("tiers", {}).items()}
    return excludes, tiers


def classify_tier(
    path: str, excludes: list[re.Pattern[str]], tiers: dict[str, tuple[list[re.Pattern[str]], list[re.Pattern[str]]]]
) -> str | None:
    if not path.startswith("Sources/") or matches_any(path, excludes):
        return None
    for name, (inc, exc) in tiers.items():
        if matches_any(path, inc) and not matches_any(path, exc):
            return name
    return ""


def assign_tiers(files: list[FileCoverage], ratchet: dict[str, Any]) -> tuple[dict[str, list[FileCoverage]], list[str]]:
    excludes, tiers = compile_tiers(ratchet)
    bucketed, unmatched = {n: [] for n in tiers}, []
    for fc in files:
        if (tier := classify_tier(fc.path, excludes, tiers)) is None:
            continue
        (bucketed[tier] if tier else unmatched).append(fc if tier else fc.path)
    return bucketed, unmatched


def aggregate(files: list[FileCoverage]) -> dict[str, Counts]:
    totals = {m: Counts() for m in METRICS}
    for fc in files:
        for m in METRICS:
            totals[m].add(fc.metrics[m].covered, fc.metrics[m].count)
    return totals


def parse_unified_diff(diff_text: str) -> tuple[dict[str, set[int]], dict[str, int]]:
    changed, net_del, old_p, new_p, old_null = {}, {}, None, None, False
    for line in diff_text.splitlines():
        if line.startswith("diff --git "):
            old_p, new_p, old_null = None, None, False
        elif line.startswith("--- a/"):
            old_p, old_null = line[6:].strip(), False
        elif line.startswith("--- /dev/null"):
            old_p, old_null = None, True
        elif line.startswith("+++ b/"):
            new_p = line[6:].strip()
        elif line.startswith("+++ /dev/null"):
            new_p = None
        elif line.startswith("@@ ") and (m := HUNK_RE.match(line)):
            old_c = int(m.group(2)) if m.group(2) is not None else 1
            new_s, new_c = int(m.group(3)), int(m.group(4)) if m.group(4) is not None else 1
            if new_p and new_c > 0:
                changed.setdefault(new_p, set()).update(range(new_s, new_s + new_c))
            src_old = old_p if old_p is not None else (None if old_null else new_p)
            if src_old and old_c > 0:
                net_del[src_old] = net_del.get(src_old, 0) + old_c
            if new_p and new_c > 0:
                net_del[new_p] = net_del.get(new_p, 0) - new_c
    return changed, net_del


def git_diff_changes(repo_root: Path, diff_base: str) -> tuple[dict[str, set[int]], dict[str, int]]:
    proc = subprocess.run(["git", "diff", "--unified=0", f"{diff_base}...HEAD"], cwd=repo_root, capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        raise RuntimeError(f"git diff failed ({diff_base}...HEAD): {proc.stderr.strip()}")
    return parse_unified_diff(proc.stdout)


def extract_line_and_region_hits(segments: list[list[Any]]) -> tuple[dict[int, int], dict[int, list[bool]]]:
    line_counts: dict[int, int] = {}
    region_hits: dict[int, list[bool]] = {}
    prev_ln, act_has, act_cnt, act_gap = None, False, 0, False
    for seg in segments:
        if len(seg) < 6:
            continue
        ln, cnt, has_c, is_entry, is_gap = int(seg[0]), int(seg[2]), bool(seg[3]), bool(seg[4]), bool(seg[5])
        if prev_ln is not None and act_has and not act_gap:
            for mid in range(prev_ln + 1, ln):
                line_counts[mid] = max(line_counts.get(mid, -1), act_cnt)
        if has_c and not is_gap:
            line_counts[ln] = max(line_counts.get(ln, -1), cnt)
            if is_entry:
                region_hits.setdefault(ln, []).append(cnt > 0)
        prev_ln, act_has, act_cnt, act_gap = ln, has_c, cnt, is_gap
    return line_counts, region_hits


def compute_diff_coverage(
    bucketed: dict[str, list[FileCoverage]], ratchet: dict[str, Any], changed: dict[str, set[int]], deleted: dict[str, int]
) -> tuple[dict[str, dict[str, Counts]], dict[str, int]]:
    excludes, tiers = compile_tiers(ratchet)
    diff_totals, tier_del = {}, {t: 0 for t in bucketed}
    for path, delta in deleted.items():
        if (tier := classify_tier(path, excludes, tiers)) and tier in tier_del:
            tier_del[tier] += delta
    for tier, files in bucketed.items():
        lc, rc = Counts(), Counts()
        for fc in files:
            if not (lines := changed.get(fc.path)):
                continue
            lcounts, rhits = extract_line_and_region_hits(fc.segments)
            for ln in lines:
                if ln in lcounts:
                    lc.add(1 if lcounts[ln] > 0 else 0, 1)
                for hit in rhits.get(ln, ()):
                    rc.add(1 if hit else 0, 1)
        diff_totals[tier] = {"line": lc, "region": rc}
    return diff_totals, tier_del


def scan_coverage_exclusions(repo_root: Path, exclude_patterns: list[str]) -> list[str]:
    excludes, hits, src = compile_res(exclude_patterns), [], repo_root / "Sources"
    if not src.exists():
        return hits
    for p in sorted(src.rglob("*")):
        if not p.is_file() or p.suffix not in SOURCE_EXTS:
            continue
        rel = p.relative_to(repo_root).as_posix()
        if not matches_any(rel, excludes):
            hits.extend(f"{rel}:{i}: {ln.strip()}" for i, ln in enumerate(p.read_text(encoding="utf-8", errors="replace").splitlines(), 1) if EXCLUSION_RE.search(ln))
    return hits


def check_path_guards(files: list[FileCoverage], ratchet: dict[str, Any]) -> list[str]:
    errors: list[str] = []
    for prefix, reqs in ratchet.get("path_guards", {}).items():
        if not (matched := [f for f in files if f.path.startswith(prefix)]):
            errors.append(f"path_guard failed: zero llvm-cov files matched '{prefix}'")
            continue
        agg = aggregate(matched)
        errors.extend(f"path_guard failed: '{prefix}' reported {m}.count == 0 (binary omitted or flag missing)" for m in reqs if agg[m].count <= 0)
    return errors


def evaluate(
    files: list[FileCoverage], ratchet: dict[str, Any], repo_root: Path,
    changed_lines: dict[str, set[int]] | None = None, net_deleted: dict[str, int] | None = None,
) -> dict[str, Any]:
    errors, notices = [], []
    bucketed, unmatched = assign_tiers(files, ratchet)
    if unmatched:
        errors.append(f"Unclassified first-party files under Sources/: {', '.join(unmatched[:20])}")
    errors.extend(check_path_guards(files, ratchet))
    excl_hits, max_excl = scan_coverage_exclusions(repo_root, ratchet.get("exclude_patterns", [])), int(ratchet.get("max_coverage_exclusions", 0))
    if len(excl_hits) > max_excl:
        errors.append(f"Coverage exclusion comments found ({len(excl_hits)} > {max_excl}): {'; '.join(excl_hits[:10])}")
    hyst, nudge, min_diff = float(ratchet.get("hysteresis_pct", 0.25)), float(ratchet.get("auto_ratchet_nudge_delta_pct", 1.0)), int(ratchet.get("min_diff_lines_for_gate", 10))
    diff_totals, tier_del = compute_diff_coverage(bucketed, ratchet, changed_lines, net_deleted or {}) if changed_lines is not None else ({}, {})
    tier_results: dict[str, dict[str, Any]] = {}
    for name, cfg in ratchet.get("tiers", {}).items():
        tfiles, floors, dfloors = bucketed[name], cfg.get("floors", {}), cfg.get("diff_floors", {})
        agg = aggregate(tfiles)
        if agg["line"].count == 0 or agg["region"].count == 0:
            errors.append(f"Tier '{name}' has 0 measured lines or regions")
        for metric, floor in floors.items():
            c = agg[metric]
            if c.count == 0:
                errors.append(f"Tier '{name}' floor requires '{metric}', but {metric}.count == 0")
            elif c.pct < floor:
                if tier_del.get(name, 0) > 0 and c.pct >= floor - hyst:
                    notices.append(f"Tier '{name}' {metric} {c.pct:.2f}% within {hyst:.2f}% hysteresis after net-deleting {tier_del[name]} lines")
                else:
                    errors.append(f"Tier '{name}' {metric} coverage {c.pct:.2f}% ({c.covered}/{c.count}) < floor {floor:.2f}%")
            elif c.pct >= floor + nudge and round_down_half(c.pct - 0.5) > floor:
                notices.append(f"Ratchet opportunity: '{name}' {metric} is {c.pct:.2f}% (floor {floor:.2f}%, suggest {round_down_half(c.pct - 0.5):.1f}%)")
        if changed_lines is not None:
            for metric, dfloor in dfloors.items():
                dc = diff_totals[name][metric]
                if dc.count >= min_diff and dc.pct < dfloor:
                    errors.append(f"PR diff coverage for '{name}' {metric} is {dc.pct:.2f}% ({dc.covered}/{dc.count}) < diff floor {dfloor:.2f}%")
        tier_results[name] = {
            "file_count": len(tfiles), "metrics": {m: agg[m].as_dict() for m in METRICS if agg[m].count > 0},
            "floors": floors, "north_star": cfg.get("north_star", {}), "diff_floors": dfloors,
            "diff": {m: diff_totals[name][m].as_dict() for m in ("line", "region")} if name in diff_totals else {},
        }
    lowest = [
        r for t in ("tier0_pure_core", "tier1_domain_engine")
        for r in sorted(
            ({"tier": t, "path": fc.path, "line_pct": round(fc.metrics["line"].pct, 2),
              "region_pct": round(fc.metrics["region"].pct, 2), "uncovered_lines": fc.metrics["line"].count - fc.metrics["line"].covered}
             for fc in bucketed.get(t, []) if fc.metrics["line"].count > 0),
            key=lambda r: (r["line_pct"], -r["uncovered_lines"], r["path"]),
        )[:10]
    ]
    return {
        "ok": not errors, "errors": errors, "notices": notices, "tiers": tier_results, "lowest_tier0_tier1": lowest,
        "files": {fc.path: {m: fc.metrics[m].as_dict() for m in METRICS if fc.metrics[m].count > 0} for tf in bucketed.values() for fc in tf},
    }


def render_markdown(report: dict[str, Any]) -> str:
    lines = [
        "## LLVM Code Coverage Gate (`dish-mac`)", "",
        "| Tier | Files | Line (Floor / Goal) | Region (Floor / Goal) | Function (Floor / Goal) | Branch / MC/DC |",
        "| :--- | ---: | :--- | :--- | :--- | :--- |",
    ]
    for name, info in report["tiers"].items():
        ms, fl, ns = info["metrics"], info["floors"], info["north_star"]
        def fmt(m: str) -> str:
            if m not in ms:
                return "-"
            fs, ns_s = (f"{fl[m]:.1f}%" if m in fl else "-"), (f"{ns[m]:.1f}%" if m in ns else "-")
            return f"**{ms[m]['pct']:.2f}%** ({fs} / {ns_s})"
        bm = "; ".join(([f"Br {fmt('branch')}"] if "branch" in ms else []) + ([f"MCDC {fmt('mcdc')}"] if "mcdc" in ms else [])) or "-"
        lines.append(f"| `{name}` | {info['file_count']} | {fmt('line')} | {fmt('region')} | {fmt('function')} | {bm} |")
    if any(info["diff"] for info in report["tiers"].values()):
        lines += ["", "### PR Diff Coverage", "", "| Tier | Changed Lines | Diff Line (Floor) | Diff Region (Floor) |", "| :--- | ---: | :--- | :--- |"]
        for name, info in report["tiers"].items():
            if not (d := info["diff"]):
                continue
            df, lc, rc = info["diff_floors"], d["line"], d["region"]
            lt = f"{lc['pct']:.2f}% ({lc['covered']}/{lc['count']})" if lc["count"] else "n/a"
            rt = f"{rc['pct']:.2f}% ({rc['covered']}/{rc['count']})" if rc["count"] else "n/a"
            lf, rf = (f"{df['line']:.1f}%" if "line" in df else "-"), (f"{df['region']:.1f}%" if "region" in df else "-")
            lines.append(f"| `{name}` | {lc['count']} | {lt} ({lf}) | {rt} ({rf}) |")
    if report["lowest_tier0_tier1"]:
        lines += ["", "### Lowest-Covered Tier 0 / Tier 1 Files", "", "| Tier | File | Line % | Region % | Uncovered Lines |", "| :--- | :--- | ---: | ---: | ---: |"]
        lines.extend(f"| `{r['tier']}` | `{r['path']}` | {r['line_pct']:.2f}% | {r['region_pct']:.2f}% | {r['uncovered_lines']} |" for r in report["lowest_tier0_tier1"])
    if report["errors"]:
        lines += ["", "### Gate Failures", ""] + [f"- {e}" for e in report["errors"]]
    return "\n".join(lines) + "\n"


def bootstrap_ratchet(report: dict[str, Any], ratchet: dict[str, Any]) -> dict[str, Any]:
    updated = json.loads(json.dumps(ratchet))
    for name, cfg in updated.get("tiers", {}).items():
        measured = report["tiers"][name]["metrics"]
        cfg["floors"] = {m: round_down_half(measured[m]["pct"] - 0.5) for m in cfg.get("floors", {}) if m in measured}
    return updated


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Enforce dish-mac LLVM coverage ratchet and PR diff gate.")
    ap.add_argument("--llvm-cov", required=True, type=Path)
    ap.add_argument("--ratchet", required=True, type=Path)
    ap.add_argument("--repo-root", type=Path, default=Path("."))
    ap.add_argument("--diff-base", default="")
    ap.add_argument("--summary-md", default="")
    ap.add_argument("--out-json", default="")
    ap.add_argument("--bootstrap", action="store_true")
    args = ap.parse_args(argv)
    root = args.repo_root.resolve()
    ratchet = json.loads(args.ratchet.read_text(encoding="utf-8"))
    changed, deleted = git_diff_changes(root, args.diff_base) if args.diff_base else (None, None)
    report = evaluate(load_llvm_cov(args.llvm_cov, root), ratchet, root, changed_lines=changed, net_deleted=deleted)
    md = render_markdown(report)
    print(md)
    for notice in report["notices"]:
        print(f"::notice::{notice}")
    if args.summary_md:
        with Path(args.summary_md).open("a", encoding="utf-8") as fh:
            fh.write("\n" + md)
    if args.out_json:
        out = Path(args.out_json)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    if args.bootstrap:
        print(json.dumps(bootstrap_ratchet(report, ratchet), indent=2))
        return 0
    for err in report["errors"]:
        print(f"::error::{err}", file=sys.stderr)
    return 0 if report["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
