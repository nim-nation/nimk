#!/bin/sh
# Render <pkg>.nimk into <pkg>.nimble without a built nimk.
#
# `nimk nimble` is authoritative; this is the chicken-and-egg bootstrap for CI
# and release jobs, where pnak must fetch `lattice` before nimk exists.
# ci/check.sh proves this script and `nimk nimble` produce the same bytes.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

for m in ./*.nimk; do
  [ -f "$m" ] || continue
  out=${m%.nimk}.nimble
  {
    echo "# Generated from $(basename "$m") by nimk. Do not edit; run \`nimk nimble\` to refresh."
    # nimk-only keys and nimk's own header comments never reach the .nimble.
    sed -e '/^name[[:space:]]*=/d' \
        -e '/^compiler[[:space:]]*=/d' \
        -e '/^# nimk /d' \
        -e '/^# .*\.nimk:/d' "$m"
  } > "$out"
  echo "rendered $out"
done