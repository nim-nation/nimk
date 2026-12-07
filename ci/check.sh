#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
nimony=${NIMONY:-nimony}
cd "$root"
"$nimony" check src/nimk.nim
"$nimony" c -d:release -o:bin/nimk src/nimk.nim
# CI renders the .nimble with ci/bootstrap-nimble.sh before nimk exists; both
# paths must produce the same bytes.
sh ci/bootstrap-nimble.sh >/dev/null
before=$(git hash-object nimk.nimble)
./bin/nimk nimble >/dev/null
after=$(git hash-object nimk.nimble)
if [ "$before" != "$after" ]; then
  echo "ci/bootstrap-nimble.sh and 'nimk nimble' disagree on nimk.nimble" >&2
  exit 1
fi

./run-tests.sh
sh ci/test_fake_pnak.sh
