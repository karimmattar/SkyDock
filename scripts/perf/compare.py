#!/usr/bin/env python3
"""Compares two runs of scripts/measure-performance.sh and prints a Markdown table.

    python3 scripts/perf/compare.py before.json after.json
    python3 scripts/perf/compare.py before-1.json,before-2.json after-1.json,after-2.json

Given several runs (comma-separated), each side is their mean. Every measure is "lower is
better". Changes within the noise of a CI runner (under 0.05 percentage points of CPU,
0.3 MB or 0.02 s) are shown as unchanged.
"""
import json
import sys

ROWS = [
    ("launchSeconds", "Launch to ready", "s", 0.02),
    ("cpuIdlePercent", "CPU, idle (30 s)", "%", 0.05),
    ("cpuCountdownPercent", "CPU, countdown in the notch (20 s)", "%", 0.05),
    ("cpuOpenPercent", "CPU, island open on Home (15 s)", "%", 0.05),
    ("cpuOpenLivePercent", "CPU, island open on Timer with a countdown (15 s)", "%", 0.05),
    ("cpuOpenClosePercent", "CPU, opening and closing the island (8 times)", "%", 0.05),
    ("cpuTabSwitchPercent", "CPU, switching tabs (27 switches)", "%", 0.05),
    ("cpuPointerPercent", "CPU, pointer moving across the screen (10 s)", "%", 0.05),
    ("footprintIdleMB", "Memory footprint, idle after launch", "MB", 0.3),
    ("footprintMB", "Memory footprint, after using the island", "MB", 0.3),
    ("footprintPeakMB", "Memory footprint, peak", "MB", 0.3),
    ("footprintClipboardMB", "Memory footprint, 4 large pictures in the clipboard", "MB", 0.3),
    ("rssMB", "Resident memory", "MB", 0.3),
    ("bundleSizeMB", "App bundle size", "MB", 0.05),
]


def cell(value, unit):
    return "n/a" if value is None else f"{value:g} {unit}"


def change(before, after, noise):
    if before is None or after is None:
        return "–"
    delta = after - before
    if abs(delta) < noise:
        return "≈ same"
    percent = f" ({delta / before * 100:+.0f} %)" if before else ""
    arrow = "▼" if delta < 0 else "▲"
    return f"{arrow} {delta:+.2f}{percent}"


def load(paths):
    """One run, or the mean of several (measures missing from a run are left out of its mean)."""
    runs = []
    for path in paths.split(","):
        with open(path) as f:
            runs.append(json.load(f))
    merged = dict(runs[0])
    for key, *_ in ROWS:
        values = [run[key] for run in runs if isinstance(run.get(key), (int, float))]
        merged[key] = round(sum(values) / len(values), 2) if values else None
    merged["runs"] = len(runs)
    return merged


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    before, after = load(sys.argv[1]), load(sys.argv[2])
    arch = after.get("arch", "")
    base = before.get("version", "Before")
    if base == after.get("version"):
        base += ", released"        # this build hasn't been given a new version yet
    print(f"### Performance: {base} → this build ({arch})\n")
    runs = min(before["runs"], after["runs"])
    note = f" Each value is the mean of {runs} runs, taken in turns on the same Mac." if runs > 1 else ""
    print(f"Lower is better everywhere. ▼ is an improvement.{note}\n")
    print(f"| Measure | {base} | This build | Change |")
    print("|---|---|---|---|")
    for key, title, unit, noise in ROWS:
        b, a = before.get(key), after.get(key)
        if b is None and a is None:
            continue
        print(f"| {title} | {cell(b, unit)} | {cell(a, unit)} | {change(b, a, noise)} |")


if __name__ == "__main__":
    main()
