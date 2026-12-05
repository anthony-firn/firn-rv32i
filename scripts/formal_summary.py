#!/usr/bin/env python3
"""Merge formal-results TSV files into one markdown table.

usage: formal_summary.py <results.tsv> [...]
Exits non-zero unless every check passed.
"""
import sys


def main() -> int:
    rows = []
    for path in sys.argv[1:]:
        with open(path) as f:
            for line in f:
                parts = line.rstrip("\n").split("\t")
                if parts and parts[0]:
                    rows.append((parts[0], parts[1] if len(parts) > 1 else "?",
                                 parts[2] if len(parts) > 2 else ""))
    rows.sort(key=lambda r: (not r[0].startswith(("reg", "pc", "causal", "unique",
                                                   "liveness", "ill", "hang", "cover")), r[0]))
    passed = sum(1 for r in rows if r[1] == "PASS")
    print(f"**riscv-formal: {passed}/{len(rows)} checks PASS**\n")
    print("| check | status | seconds |")
    print("|---|---|---|")
    for name, status, secs in rows:
        print(f"| {name} | {status} | {secs} |")
    return 0 if rows and passed == len(rows) else 1


if __name__ == "__main__":
    sys.exit(main())
