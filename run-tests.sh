#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
nimony=${NIMONY:-nimony}
cd "$root"
# The fake-toolchain integration tests below drive the real binary.
mkdir -p bin
"$nimony" c -d:release -o:bin/nimk src/nimk.nim
for t in tests/test_*.nim; do
  echo "== $t"
  "$nimony" c -r -p:src -p:deps/lattice/src "$t"
done
sh ci/test_fake_pnak.sh
sh ci/test_fake_nimony.sh
