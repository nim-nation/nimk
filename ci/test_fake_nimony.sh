#!/bin/sh
# Integration test for `nimk build`, `nimk run` and `nimk task`.
#
# A fake nimony records its argv and "compiles" the requested binary into a
# shell script. nimk must invoke it with an argv array (no shell), honour
# --dry-run, run the produced binary and propagate exit statuses.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
nimk="$root/bin/nimk"
[ -x "$nimk" ] || { echo "FAIL: build bin/nimk first"; exit 1; }
nifler=$(command -v nifler || true)
[ -n "$nifler" ] || { echo "FAIL: nifler is required for .nimk coverage"; exit 1; }
PATH="$(dirname "$nifler"):$PATH"
export PATH

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/tc" "$T/proj/src"
log="$T/nimony.log"
: > "$log"

cat > "$T/tc/nimony" <<'EOF'
#!/bin/sh
{
  printf 'CALL'
  for a in "$@"; do printf ' <%s>' "$a"; done
  printf '\n'
} >> "$NIMONY_LOG"
out=""
for a in "$@"; do
  case "$a" in -o:*) out=${a#-o:} ;; esac
done
[ -n "$out" ] || exit 0
[ "${FAKE_NIMONY_NO_ARTIFACT:-0}" = 1 ] && exit 0
mkdir -p "$(dirname "$out")"
cat > "$out" <<'BIN'
#!/bin/sh
printf 'ran'
for a in "$@"; do printf ' <%s>' "$a"; done
printf '\n'
exit "${FAKE_BIN_EXIT:-0}"
BIN
chmod +x "$out"
exit "${FAKE_NIMONY_EXIT:-0}"
EOF
chmod +x "$T/tc/nimony"

cd "$T/proj"
cat > app.nimble <<'EOF'
version = "0.1.0"
srcDir = "src"
bin = @["app", "tool"]
binDir = "dist"
backend = "c"

task greet, "saluda", "echo hola"
task shout, "grita":
  echo "a", "b"
task dynamic, "nimscript":
  exec "echo " & "hola"
task fail, "falla", "sh -c 'exit 7'"
EOF

export NIMK_TOOLCHAIN="$T/tc"
export NIMONY_LOG="$log"

# build: every declared bin, backend first, output under binDir.
"$nimk" build >/dev/null
[ -x dist/app ] || { echo "FAIL: build did not create dist/app"; exit 1; }
[ -x dist/tool ] || { echo "FAIL: build did not create dist/tool"; exit 1; }
grep -Fq 'CALL <c> <' "$log" ||
  { echo "FAIL: backend not first"; exit 1; }
grep -Fq '/src/app.nim' "$log" ||
  { echo "FAIL: bad app source"; exit 1; }
grep -Fq '/dist/app>' "$log" ||
  { echo "FAIL: bad app output"; exit 1; }
grep -Fq '/src/tool.nim' "$log" ||
  { echo "FAIL: bad tool source"; exit 1; }
grep -Fq '/dist/tool>' "$log" ||
  { echo "FAIL: bad tool output"; exit 1; }

# Release and backend selection.
"$nimk" build app --release --backend n >/dev/null
grep -Fq 'CALL <n> <-d:release>' "$log" ||
  { echo "FAIL: release/backend argv"; exit 1; }

# nimk owns the output path: reject compiler -o overrides before nimony runs.
calls=$(wc -l < "$log" | tr -d ' ')
set +e
"$nimk" build app -o:/tmp/escaping-output >/tmp/o 2>/tmp/e
rc=$?
set -e
[ "$rc" = 2 ] || { echo "FAIL: -o: status was $rc"; exit 1; }
grep -Fq 'cannot replace nimk' /tmp/e ||
  { echo "FAIL: -o: diagnostic missing"; cat /tmp/e; exit 1; }
[ "$((calls))" = "$(wc -l < "$log" | tr -d ' ')" ] ||
  { echo "FAIL: -o: reached nimony"; exit 1; }
[ ! -e /tmp/escaping-output ] || { echo "FAIL: -o: created artifact"; exit 1; }

# run: compile, then execute the produced binary with argv after `--`.
out=$("$nimk" run app -- a "b c")
printf '%s\n' "$out" | grep -q 'ran <a> <b c>' ||
  { echo "FAIL: run argv: $out"; exit 1; }
"$nimk" run >/dev/null 2>&1 && { echo "FAIL: ambiguous run succeeded"; exit 1; }
out=$("$nimk" run --json tool -- x)
printf '%s\n' "$out" | grep -q '"ok":true' ||
  { echo "FAIL: run --json: $out"; exit 1; }
printf '%s\n' "$out" | grep -q '"stdout":"ran <x>' ||
  { echo "FAIL: run --json stdout: $out"; exit 1; }

# Dry run: no compiler, no binary.
rm -rf dist
calls=$(wc -l < "$log" | tr -d ' ')
out=$("$nimk" build --dry-run)
printf '%s\n' "$out" | grep -q 'would run:' ||
  { echo "FAIL: build --dry-run did not report"; exit 1; }
[ ! -e dist ] || { echo "FAIL: build --dry-run wrote output"; exit 1; }
[ "$((calls))" = "$(wc -l < "$log" | tr -d ' ')" ] ||
  { echo "FAIL: build --dry-run ran nimony"; exit 1; }
out=$("$nimk" run --dry-run app -- z)
printf '%s\n' "$out" | grep -q "would run: .*/dist/app z" ||
  { echo "FAIL: run --dry-run did not report"; exit 1; }
[ "$((calls))" = "$(wc -l < "$log" | tr -d ' ')" ] ||
  { echo "FAIL: run --dry-run ran a process"; exit 1; }

# A failing compiler propagates its status.
set +e
FAKE_NIMONY_EXIT=9 "$nimk" build app >/dev/null 2>&1
rc=$?
set -e
[ "$rc" = 9 ] || { echo "FAIL: nimony exit status was $rc, expected 9"; exit 1; }

# Exit zero without the promised artifact is still a failed build.
rm -f dist/app
set +e
FAKE_NIMONY_NO_ARTIFACT=1 "$nimk" build app >/tmp/o 2>/tmp/e
rc=$?
set -e
[ "$rc" = 1 ] || { echo "FAIL: missing artifact status was $rc"; exit 1; }
grep -Fq 'did not produce' /tmp/e ||
  { echo "FAIL: missing artifact diagnostic"; cat /tmp/e; exit 1; }

# task: list, inline command, block echo, JSON, unsupported and exit status.
out=$("$nimk" task)
printf '%s\n' "$out" | grep -q '^greet  saluda$' ||
  { echo "FAIL: task list: $out"; exit 1; }
out=$("$nimk" task greet)
[ "$out" = "hola" ] || { echo "FAIL: inline task: $out"; exit 1; }
out=$("$nimk" task shout)
[ "$out" = "ab" ] || { echo "FAIL: echo concatenation: $out"; exit 1; }
out=$("$nimk" task greet extra --json)
printf '%s\n' "$out" | grep -q '"ok":true' ||
  { echo "FAIL: task --json: $out"; exit 1; }
printf '%s\n' "$out" | grep -q '"args":\["hola","extra"\]' ||
  { echo "FAIL: task --json args: $out"; exit 1; }
set +e
"$nimk" task dynamic >/dev/null 2>&1
rc=$?
set -e
[ "$rc" = 1 ] || { echo "FAIL: unsupported task status was $rc"; exit 1; }
set +e
"$nimk" task fail >/dev/null 2>&1
rc=$?
set -e
[ "$rc" = 7 ] || { echo "FAIL: task exit status was $rc, expected 7"; exit 1; }

# Tasks need no toolchain at all.
out=$(env -u NIMK_TOOLCHAIN PATH=/usr/bin:/bin "$nimk" task greet)
[ "$out" = "hola" ] || { echo "FAIL: task without toolchain: $out"; exit 1; }

# A .nimk manifest uses nifler for parsing, but still needs no nimony/pnak.
cat > app.nimk <<'EOF'
version = "0.1.0"
srcDir = "src"
bin = @["app"]
binDir = "dist"
task greet, "saluda", "echo hola"
task prepare, "prepara", "printf nimk"
EOF
out=$("$nimk" task greet)
[ "$out" = "hola" ] || { echo "FAIL: .nimk task: $out"; exit 1; }
out=$("$nimk" task --dry-run prepare)
[ "$out" = "would run: printf nimk" ] ||
  { echo "FAIL: .nimk task dry-run: $out"; exit 1; }
calls=$(wc -l < "$log" | tr -d ' ')
out=$("$nimk" build --dry-run --json)
printf '%s\n' "$out" | grep -q '"dryRun":true' ||
  { echo "FAIL: .nimk build dry-run: $out"; exit 1; }
[ "$calls" = "$(wc -l < "$log" | tr -d ' ')" ] ||
  { echo "FAIL: .nimk build dry-run ran nimony"; exit 1; }

echo "ok: fake nimony build/run/task integration"