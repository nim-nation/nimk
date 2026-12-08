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

# The same byte-for-byte contract must hold for comments that look like
# boilerplate, colon-form keys, blank lines and CRLF input. Each fixture gets
# its own tree: the bootstrap script cds to the tree holding its manifest, and
# `nimk nimble` requires exactly one `.nimk` manifest.
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
check_bootstrap_fixture() {
  name=$1
  dir="$T/$name"
  mkdir -p "$dir/ci"
  cp ci/bootstrap-nimble.sh "$dir/ci/"
  cp "$T/$name.nimk" "$dir/$name.nimk"
  (
    cd "$dir"
    sh ci/bootstrap-nimble.sh >/dev/null
    cp "$name.nimble" "$name.bootstrap.nimble"
    rm -f "$name.nimble"
    "$root/bin/nimk" nimble >/dev/null
    if ! cmp -s "$name.nimble" "$name.bootstrap.nimble"; then
      echo "bootstrap mismatch for $name.nimk" >&2
      diff -u "$name.bootstrap.nimble" "$name.nimble" >&2 || true
      exit 1
    fi
  )
}
cat > "$T/odd.nimk" <<'EOF'
# odd.nimk: manifest intent.
# nimk renders odd.nimble on the fly for pnak; `nimk nimble` writes it next to this file.
# nimk notes
# odd.nimk: user comment
name = "odd"
compiler: "colon key"
bin = @["odd"]

task t, "d":
  name = "nested"
  compiler = "nested"
  echo "x"

EOF
printf 'name = "crlf"\r\ncompiler = "nimony"\r\n\r\nbinDir = "out"\r\n\r\n' > "$T/crlf.nimk"
printf 'name = "blank"\n\n\nbinDir = "out"\n\n\n' > "$T/blank.nimk"
for f in odd crlf blank; do
  check_bootstrap_fixture "$f"
done
rm -rf "$T"
trap - EXIT

# Tests live in run-tests.sh, a separate CI job (test stage):
#   ./ci/check.sh && ./run-tests.sh
