#!/usr/bin/env python3
"""Compares two runs of scripts/measure-performance.sh and prints a Markdown table.

    python3 scripts/perf/compare.py before.json after.json

Every measure is "lower is better". Changes within the noise of a CI runner (under 0.05
percentage points of CPU, 0.3 MB or 0.02 s) are shown as unchanged.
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
    ("cpuTabSwitchPercent", "CPU, switching tabs (18 switches)", "%", 0.05),
    ("cpuPointerPercent", "CPU, pointer moving across the screen (10 s)", "%", 0.05),
    ("footprintIdleMB", "Memory footprint, idle after launch", "MB", 0.3),
    ("footprintMB", "Memory footprint, after using the island", "MB", 0.3),
    ("footprintPeakMB", "Memory footprint, peak", "MB", 0.3),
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


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    with open(sys.argv[1]) as f:
        before = json.load(f)
    with open(sys.argv[2]) as f:
        after = json.load(f)
    arch = after.get("arch", "")
    print(f"### Performance: {before.get('version', 'before')} → {after.get('version', 'after')} ({arch})\n")
    print("Lower is better everywhere. ▼ is an improvement.\n")
    print(f"| Measure | {before.get('version', 'Before')} | This build | Change |")
    print("|---|---|---|---|")
    for key, title, unit, noise in ROWS:
        if key not in before and key not in after:
            continue
        b, a = before.get(key), after.get(key)
        print(f"| {title} | {cell(b, unit)} | {cell(a, unit)} | {change(b, a, noise)} |")


if __name__ == "__main__":
    main()
