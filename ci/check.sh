#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
nimony=${NIMONY:-nimony}
cd "$root"
"$nimony" check src/nimk.nim
"$nimony" c -d:release -o:bin/nimk src/nimk.nim
./run-tests.sh
sh ci/test_fake_pnak.sh
