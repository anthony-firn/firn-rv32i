#!/usr/bin/env python3
"""Merge formal-results TSV files into one markdown table.

usage: formal_summary.py --expect N <results.tsv> [...]
Exits non-zero unless there are exactly N results and every one is PASS, so
a missing shard or a check that did not run cannot pass unnoticed.
"""
import argparse
import sys


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--expect", type=int, required=True, help="number of checks that must be reported")
    ap.add_argument("files", nargs="+")
    args = ap.parse_args()

    rows = []
    for path in args.files:
        with open(path) as f:
            for line in f:
                parts = line.rstrip("\n").split("\t")
                if parts and parts[0]:
                    rows.append((parts[0], parts[1] if len(parts) > 1 else "?",
                                 parts[2] if len(parts) > 2 else ""))
    rows.sort(key=lambda r: (not r[0].startswith(("memcheck", "reg", "pc", "causal", "unique",
                                                   "liveness", "ill", "hang", "cover")), r[0]))
    names = [r[0] for r in rows]
    dupes = sorted({n for n in names if names.count(n) > 1})
    passed = sum(1 for r in rows if r[1] == "PASS")
    print(f"**formal: {passed}/{len(rows)} checks PASS ({args.expect} expected)**\n")
    print("| check | status | seconds |")
    print("|---|---|---|")
    for name, status, secs in rows:
        print(f"| {name} | {status} | {secs} |")
    if len(rows) != args.expect:
        print(f"\nERROR: {len(rows)} results, expected {args.expect}")
    if dupes:
        print(f"\nERROR: reported more than once: {', '.join(dupes)}")
    ok = len(rows) == args.expect and not dupes and passed == len(rows)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
