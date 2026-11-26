#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
pin=aef52acff84c45edde61ae610cc2c964802b9a38
upstream=https://github.com/withfig/autocomplete.git
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT

git clone --quiet --filter=blob:none --depth 1 --no-checkout "$upstream" "$scratch/upstream"
if ! git -C "$scratch/upstream" cat-file -e "$pin^{commit}" 2>/dev/null; then
  git -C "$scratch/upstream" fetch --quiet --depth 1 origin "$pin"
fi

mkdir -p "$scratch/static"
for name in git cd ls brew swift; do
  git -C "$scratch/upstream" show "$pin:src/$name.ts" > "$scratch/static/$name.ts"
done
swiftc -parse-as-library "$root/scripts/fig-spec-import.swift" -o "$scratch/import-fig"
"$scratch/import-fig" "$scratch/static" "$root/Resources/completion-specs"
