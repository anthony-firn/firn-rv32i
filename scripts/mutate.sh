#!/usr/bin/env bash
# Write a copy of rtl/firn_rv32i.v with one bug from formal/mutants.tsv
# injected, and fail if the sed expression no longer changes the RTL.
#
# usage: scripts/mutate.sh <mutant id> <output .v>
set -euo pipefail

ID=${1:?usage: $0 <mutant id> <output .v>}
OUT=${2:?output file}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
RTL="$ROOT/rtl/firn_rv32i.v"

expr=$(awk -F'\t' -v id="$ID" '!/^#/ && $1 == id {print $3}' "$ROOT/formal/mutants.tsv")
if [[ -z "$expr" ]]; then
  echo "mutate.sh: no mutant '$ID' in formal/mutants.tsv" >&2
  exit 1
fi
sed "$expr" "$RTL" > "$OUT"
if cmp -s "$RTL" "$OUT"; then
  echo "mutate.sh: mutant '$ID' did not change the RTL" >&2
  exit 1
fi
