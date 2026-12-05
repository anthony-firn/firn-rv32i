#!/usr/bin/env bash
# Build and run the rv32ui riscv-tests on firn_rv32i in Icarus Verilog.
#
# usage: scripts/run_riscv_tests.sh <riscv-tests checkout> [build dir]
#
# The test list is read from isa/rv32ui/Makefrag, so it follows the pinned
# upstream commit. Pass rule (tohost convention): the core halts on ECALL
# (cause 11) after writing tohost = 1. ma_data needs hardware support for
# misaligned loads/stores, which this core does not have (it traps instead,
# as the spec allows), so for ma_data the expected result is a halt with
# cause 4 (load address misaligned) and tohost never written.
set -euo pipefail

RT=${1:?usage: $0 <riscv-tests dir> [build dir]}
OUT=${2:-build/riscv-tests}
CROSS=${CROSS:-riscv64-unknown-elf-}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
EXPECT_TRAP="ma_data"

mkdir -p "$OUT"
iverilog -g2012 -DFIRN_RVFI -o "$OUT/tb.vvp" "$ROOT/sim/tb.v" "$ROOT/rtl/firn_rv32i.v"

tests=$(awk '/^rv32ui_sc_tests/{f=1; next} f && /^[[:space:]]*$/{exit} f{gsub(/\\/, ""); print}' \
        "$RT/isa/rv32ui/Makefrag" | xargs -n1)

pass=0; fail=0; xtrap=0; total=0
results="$OUT/results.md"
{
  echo "| test | result | cycles | instret |"
  echo "|---|---|---|---|"
} > "$results"

for t in $tests; do
  name="rv32ui-p-$t"
  total=$((total + 1))
  "${CROSS}gcc" -march=rv32i_zifencei -mabi=ilp32 -static -mcmodel=medany -fvisibility=hidden \
      -nostdlib -nostartfiles -I "$ROOT/tests/riscv-tests/env" -I "$RT/isa/macros/scalar" \
      -T "$ROOT/tests/riscv-tests/link.ld" "$RT/isa/rv32ui/$t.S" -o "$OUT/$name.elf"
  "${CROSS}objcopy" -O binary "$OUT/$name.elf" "$OUT/$name.bin"
  python3 "$ROOT/scripts/bin2hex.py" "$OUT/$name.bin" "$OUT/$name.hex"
  tohost=$("${CROSS}nm" "$OUT/$name.elf" | awk '$3 == "tohost" {print $1}')
  vvp -n "$OUT/tb.vvp" +hex="$OUT/$name.hex" +tohost="$tohost" +max_cycles=200000 > "$OUT/$name.log" 2>&1 || true
  line=$(grep -E '^(HALT|TIMEOUT)' "$OUT/$name.log" | tail -n1 || true)
  cycles=$(sed -n 's/.* cycles=\([0-9]*\).*/\1/p' <<< "$line")
  instret=$(sed -n 's/.* instret=\([0-9]*\).*/\1/p' <<< "$line")
  if [[ " $EXPECT_TRAP " == *" $t "* ]]; then
    if [[ "$line" == "HALT cause=4 "* && "$line" == *" tohost_written=0 "* ]]; then
      result="expected trap (misaligned load, cause 4)"; xtrap=$((xtrap + 1))
    else
      result="FAIL: $line"; fail=$((fail + 1))
    fi
  elif [[ "$line" == "HALT cause=11 "* && "$line" == *" tohost=00000001 tohost_written=1 "* ]]; then
    result="PASS"; pass=$((pass + 1))
  else
    result="FAIL: $line"; fail=$((fail + 1))
  fi
  printf '%-24s %s\n' "$name" "$result"
  echo "| $name | $result | ${cycles:-} | ${instret:-} |" >> "$results"
  if [[ "$result" == FAIL* ]]; then
    vvp -n "$OUT/tb.vvp" +hex="$OUT/$name.hex" +tohost="$tohost" +max_cycles=200000 +trace 2>&1 | tail -n 40 || true
  fi
done

summary="rv32ui: $pass/$((total - xtrap)) passed; $xtrap expected trap ($EXPECT_TRAP); $fail failed; $total tests in Makefrag"
echo "$summary"
{ echo; echo "$summary"; } >> "$results"
[[ $fail -eq 0 ]]
