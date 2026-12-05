#!/usr/bin/env bash
# Negative controls for the riscv-formal setup: inject a known bug into a copy
# of the core and require the named check to FAIL. A check that still passes
# would be vacuous for that bug.
#
# usage: scripts/formal_mutants.sh <riscv-formal checkout>
set -euo pipefail

RF=${1:?usage: $0 <riscv-formal dir>}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
RESULTS=${RESULTS:-mutants.md}
DIR="$RF/cores/firn_rv32i_mut"

printf '| injected bug | check | result |\n|---|---|---|\n' > "$RESULTS"
fail=0

mutant() {  # <description> <check> <sed expression>
  local name=$1 check=$2 expr=$3 st result
  rm -rf "$DIR"
  mkdir -p "$DIR"
  cp "$ROOT/formal/wrapper.sv" "$ROOT/formal/checks.cfg" "$DIR/"
  sed "$expr" "$ROOT/rtl/firn_rv32i.v" > "$DIR/firn_rv32i_mut.v"
  if cmp -s "$ROOT/rtl/firn_rv32i.v" "$DIR/firn_rv32i_mut.v"; then
    echo "mutant '$name': sed expression did not change the RTL" >&2
    fail=1
    return
  fi
  (cd "$DIR" && python3 ../../checks/genchecks.py > /dev/null)
  make -C "$DIR/checks" "$check" > "$DIR/make.log" 2>&1 || true
  st=$(awk '{print $1}' "$DIR/checks/$check/status" 2>/dev/null || echo ERROR)
  if [[ "$st" == FAIL ]]; then
    result="caught (check FAILs)"
  else
    result="NOT caught ($st)"
    fail=1
  fi
  echo "| $name | \`$check\` | $result |" | tee -a "$RESULTS"
}

mutant "SUB computes ADD" insn_sub_ch0 \
  's/? diff\[31:0\] : rs1_val + alu_b/? rs1_val + alu_b : rs1_val + alu_b/'
mutant "LB zero-extends instead of sign-extending" insn_lb_ch0 \
  "s/ld_value = {{24{ld_shifted\[7\]}}, ld_shifted\[7:0\]};/ld_value = {24'd0, ld_shifted[7:0]};/"
mutant "no rs1 forwarding (read-after-write hazard)" reg_ch0 \
  's/fwd1 ? fwd_val : rf_rdata1/rf_rdata1/'
mutant "taken branch does not squash the wrong-path instruction" pc_fwd_ch0 \
  "s/ex_valid <= !redirect;/ex_valid <= 1'b1;/"

rm -rf "$DIR"
exit $fail
