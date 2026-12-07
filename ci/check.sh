#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
nimony=${NIMONY:-nimony}
cd "$root"
"$nimony" check src/nimk.nim
"$nimony" c -d:release -o:bin/nimk src/nimk.nim
# CI renders the .nimble with ci/bootstrap-nimble.sh before nimk exists; both
# paths must produce the same bytes. No git, so a tarball checkout works too.
sh ci/bootstrap-nimble.sh >/dev/null
cp nimk.nimble nimk.bootstrap.nimble
./bin/nimk nimble >/dev/null
if ! cmp -s nimk.bootstrap.nimble nimk.nimble; then
  echo "ci/bootstrap-nimble.sh and 'nimk nimble' disagree on nimk.nimble" >&2
  rm -f nimk.bootstrap.nimble
  exit 1
fi
rm -f nimk.bootstrap.nimble

./run-tests.sh
sh ci/test_fake_pnak.sh
