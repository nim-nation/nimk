#!/bin/sh
# Integration test with an observed fake pnak: nimk must call it with an argv
# array, must not clone anything itself, and must refuse pnak.nif.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
nimk="$root/bin/nimk"
[ -x "$nimk" ] || { echo "FAIL: build bin/nimk first"; exit 1; }

T=$(mktemp -d)
tc="$T/tc"
mkdir -p "$tc"
log="$T/pnak.log"
cat > "$tc/pnak" <<EOF
#!/bin/sh
if [ "\${1:-}" = "--version" ]; then
  echo 0.1.0
  exit 0
fi
printf '%s\\n' "\$*" >> "$log"
# Emulate pnak's path block so nimk's postcondition holds.
if [ "\${1:-}" = "fetch" ]; then
  printf '# >>> pnak begin (managed block — do not edit) <<<\\nsrc\\n# <<< pnak end >>>\\n' > nimony.paths
fi
exit 0
EOF
# .nimk needs a real nifler; pnak and nimony stay fake.
real_nifler=$(command -v nifler || true)
if [ -n "$real_nifler" ]; then
  ln -s "$real_nifler" "$tc/nifler"
else
  printf '#!/bin/sh\nexit 0\n' > "$tc/nifler"
fi
printf '#!/bin/sh\nexit 0\n' > "$tc/nimony"
chmod +x "$tc/pnak" "$tc/nifler" "$tc/nimony"

mkdir -p "$T/proj/src"
cd "$T/proj"
cat > app.nimble <<'EOF'
version = "0.1.0"
author = "test"
description = "test"
license = "MIT"
srcDir = "src"
requires "nim >= 0.6.5"
EOF

NIMK_TOOLCHAIN="$tc" "$nimk" install >/dev/null
grep -q '^fetch ' "$log" || { echo "FAIL: nimk did not call pnak fetch"; exit 1; }

NIMK_TOOLCHAIN="$tc" "$nimk" add https://example.com/x --deps-dir vendor --jobs 2 >/dev/null
grep -q 'requires "https://example.com/x"' app.nimble || { echo "FAIL: manifest not updated"; exit 1; }
grep -q -- '--depsdir:vendor' "$log" || { echo "FAIL: --deps-dir not forwarded"; exit 1; }
grep -q -- '--parallel:2' "$log" || { echo "FAIL: --jobs not forwarded"; exit 1; }

# A .nimk project: nimk renders <pkg>.nimble for pnak and removes it after.
if [ -z "$real_nifler" ]; then
  echo "skip: .nimk integration needs nifler on PATH"
  echo "ok: fake pnak integration"
  exit 0
fi
mkdir -p "$T/proj2/src"
cd "$T/proj2"
cat > app.nimk <<'EOF'
version = "0.1.0"
author = "test"
description = "test"
license = "MIT"
srcDir = "src"
compiler = "nimony"
requires "nim >= 0.6.5"
EOF
NIMK_TOOLCHAIN="$tc" "$nimk" install >/dev/null
grep -q 'app.nimble' "$log" || { echo "FAIL: nimk did not hand .nimble to pnak"; exit 1; }
[ ! -f app.nimble ] || { echo "FAIL: generated .nimble was left behind"; exit 1; }

# --dry-run writes nothing and never runs pnak.
calls=$(wc -l < "$log")
NIMK_TOOLCHAIN="$tc" "$nimk" install --dry-run >/dev/null
[ ! -f app.nimble ] || { echo "FAIL: --dry-run wrote the .nimble"; exit 1; }
[ "$(wc -l < "$log")" = "$calls" ] || { echo "FAIL: --dry-run ran pnak"; exit 1; }

# Rendering is pure text: no toolchain, no nifler.
env -u NIMK_TOOLCHAIN PATH=/usr/bin:/bin "$nimk" nimble >/dev/null ||
  { echo "FAIL: nimble needs a toolchain"; exit 1; }
[ -f app.nimble ] || { echo "FAIL: nimble did not write the file"; exit 1; }
rm -f app.nimble

NIMK_TOOLCHAIN="$tc" "$nimk" nimble >/dev/null
[ -f app.nimble ] || { echo "FAIL: nimk nimble did not write the file"; exit 1; }
grep -q 'compiler =' app.nimble && { echo "FAIL: nimk-only key leaked into .nimble"; exit 1; }
NIMK_TOOLCHAIN="$tc" "$nimk" nimble >/dev/null
grep -q 'srcDir = "src"' app.nimble || { echo "FAIL: .nimble lost srcDir"; exit 1; }

cd "$T/proj"
touch pnak.nif
if NIMK_TOOLCHAIN="$tc" "$nimk" install >/dev/null 2>&1; then
  echo "FAIL: pnak.nif should be refused"
  exit 1
fi
rm -f pnak.nif

echo "ok: fake pnak integration"