#!/usr/bin/env python3
"""Summarize yosys and nextpnr results as markdown.

usage: fpga_report.py <ice40|ecp5> <build dir>
Reads stat-<arch>.json and stat-core-<arch>.json (yosys `stat -json`) and
report-<arch>.json (nextpnr --report).
"""
import json
import sys

CELLS = {
    "ice40": {"lut": ("SB_LUT4",), "carry": ("SB_CARRY",), "bram": ("SB_RAM40_4K",)},
    "ecp5": {"lut": ("LUT4",), "carry": ("CCU2C",), "bram": ("DP16KD", "PDPW16KD"),
             "lutram": ("TRELLIS_DPR16X4",)},
}


def cell_counts(path):
    with open(path) as f:
        stat = json.load(f)
    design = stat.get("design") or next(iter(stat["modules"].values()))
    return design.get("num_cells_by_type", {})


def count(cells, names):
    return sum(int(v) for k, v in cells.items() if k in names)


def ffs(cells):
    return sum(int(v) for k, v in cells.items()
               if k.startswith("SB_DFF") or k == "TRELLIS_FF")


def main() -> int:
    arch, build = sys.argv[1], sys.argv[2]
    kinds = CELLS[arch]
    soc = cell_counts(f"{build}/stat-{arch}.json")
    core = cell_counts(f"{build}/stat-core-{arch}.json")
    with open(f"{build}/report-{arch}.json") as f:
        report = json.load(f)

    device = "iCE40 UP5K (sg48)" if arch == "ice40" else "ECP5 LFE5U-25F (CABGA256)"
    print(f"### {device}\n")
    print("| | core only (yosys) | SoC (yosys) |")
    print("|---|---|---|")
    for label, key in (("LUT4", "lut"), ("carry cells", "carry"), ("block RAM", "bram"),
                       ("LUT RAM", "lutram")):
        if key in kinds:
            print(f"| {label} | {count(core, kinds[key])} | {count(soc, kinds[key])} |")
    print(f"| flip-flops | {ffs(core)} | {ffs(soc)} |\n")

    print("| nextpnr resource | used | available |")
    print("|---|---|---|")
    for name, u in sorted(report.get("utilization", {}).items()):
        if u.get("used"):
            print(f"| {name} | {u['used']} | {u['available']} |")
    print()
    for clk, t in report.get("fmax", {}).items():
        print(f"**fmax ({clk}): {t['achieved']:.2f} MHz** (constraint {t['constraint']:.2f} MHz)\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
