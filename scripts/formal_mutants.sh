#!/usr/bin/env bash
# Negative controls for the formal checks: for each bug in formal/mutants.tsv,
# inject it into a copy of the core, run the named check and require it to
# FAIL. A check that still passes would be vacuous for that bug.
#
# usage: scripts/formal_mutants.sh <riscv-formal checkout>
#   RESULTS=f  markdown table to write (default: mutants.md)
#   LOGS=d     where to keep each mutant's logfile.txt and counterexample
#              trace (default: mutant-logs)
# For each mutant the table names the assertion that failed, with its line
# from the checker source, so the reason for the FAIL can be checked.
set -euo pipefail

RF=${1:?usage: $0 <riscv-formal dir>}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
RESULTS=${RESULTS:-mutants.md}
LOGS=${LOGS:-mutant-logs}
CORE=firn_rv32i_mut
DIR="$RF/cores/$CORE"

printf '| injected bug | check | result | assertion that failed |\n|---|---|---|---|\n' > "$RESULTS"
mkdir -p "$LOGS"
fail=0; total=0; caught=0

while IFS=$'\t' read -r -u 3 id check _expr desc; do
  [[ -z "$id" || "$id" == \#* || "$check" == sim:* ]] && continue
  total=$((total + 1))
  echo "=== $id: $desc (expect $check to FAIL)"
  "$ROOT/scripts/mutate.sh" "$id" "$RF/$CORE.v"
  "$ROOT/scripts/formal_gen.sh" "$RF" "$CORE" "$RF/$CORE.v" > /dev/null
  rm "$RF/$CORE.v"
  cdir="$DIR/checks/$check"
  make -C "$DIR/checks" "$check" > "$DIR/make.log" 2>&1 || true
  st=$(awk '{print $1}' "$cdir/status" 2>/dev/null || echo ERROR)

  mkdir -p "$LOGS/$id"
  cp "$cdir/logfile.txt" "$LOGS/$id/" 2>/dev/null || cp "$DIR/make.log" "$LOGS/$id/"
  cp "$cdir"/engine_*/trace*.vcd "$LOGS/$id/" 2>/dev/null || true

  why=""
  line=$(grep -m1 'Assert failed in' "$cdir/logfile.txt" 2>/dev/null || true)
  if [[ -n "$line" ]]; then
    echo "$line"
    loc=$(grep -oE '[A-Za-z0-9_]+\.s?v:[0-9]+' <<< "${line#*Assert failed in}" | head -n1 || true)
    src=""
    if [[ -n "$loc" && -f "$cdir/src/${loc%%:*}" ]]; then
      src=$(sed -n "${loc##*:}p" "$cdir/src/${loc%%:*}" | sed 's/^[[:space:]]*//; s/|/\\|/g')
    fi
    why="\`$loc\` \`$src\`"
  fi

  if [[ "$st" == FAIL && -n "$line" ]]; then
    result="caught (check FAILs)"; caught=$((caught + 1))
  else
    result="NOT caught ($st)"; fail=1
  fi
  echo "| $desc | \`$check\` | $result | $why |" | tee -a "$RESULTS"
done 3< "$ROOT/formal/mutants.tsv"

rm -rf "$DIR"
summary="$caught/$total injected bugs caught"
echo "$summary"
{ echo; echo "**$summary**"; } >> "$RESULTS"
[[ $fail -eq 0 && $total -gt 0 ]]
