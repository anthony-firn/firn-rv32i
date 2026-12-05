#!/usr/bin/env bash
# Copy a core into a riscv-formal checkout and generate its checks: the
# riscv-formal ones (genchecks.py with formal/checks.cfg) plus the memory and
# reset checks of formal/memcheck.sby, which are added to the same makefile
# as memcheck_imem, memcheck_dmem, memcheck_reset and memcheck_trap.
#
# usage: scripts/formal_gen.sh <riscv-formal dir> <core name> <rtl file>
set -euo pipefail

RF=${1:?usage: $0 <riscv-formal dir> <core name> <rtl file>}
CORE=${2:?core name}
RTL=${3:?rtl file}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DIR="$RF/cores/$CORE"

rm -rf "$DIR"
mkdir -p "$DIR"
cp "$ROOT/formal/wrapper.sv" "$ROOT/formal/checks.cfg" "$DIR/"
cp "$RTL" "$DIR/$CORE.v"
(cd "$DIR" && python3 ../../checks/genchecks.py)

cp "$ROOT/formal/memcheck.sv" "$ROOT/formal/memcheck.sby" "$DIR/checks/"
cp "$RTL" "$DIR/checks/firn_rv32i.v"
tasks="imem dmem reset trap"
sed -i "s/^all:/all:$(printf ' memcheck_%s' $tasks)/" "$DIR/checks/makefile"
# Each task gets its own workdir (-d). Without -d, SBY keeps one status
# database for all tasks of a .sby file and each task deletes it on start
# (-f), so tasks run in parallel by make -j can fail with an SQLite error.
for t in $tasks; do
  printf 'memcheck_%s: memcheck_%s/status\nmemcheck_%s/status:\n\tsby -f -d memcheck_%s memcheck.sby %s\n.PHONY: memcheck_%s\n' \
    "$t" "$t" "$t" "$t" "$t" "$t" >> "$DIR/checks/makefile"
done
echo "Added $(wc -w <<< "$tasks") memory/reset checks."
