import std/[syncio, assertions, os, paths, dirs, tempfiles]
import nimk/lock

{.feature: "assumeSync".}
import nimk/manifest

var checks = 0
proc check(cond: bool; what: string) =
  inc checks
  if not cond:
    raiseAssert("FAIL: " & what)

let nif = "(.nif27)\n(stmts\n  (requires \"file\\3A///tmp/dep\" \"abc1234\")\n  (requires \"https\\3A//example.com/x\" \"def5678\"))\n"
let parsed = parsePnakNif(nif, "pnak.nif")
check(parsed.isOk, "parse nif")
let pkgs = parsed.get(@[])
check(pkgs.len == 2, "two packages")
check(pkgs[0].url == "file:///tmp/dep", "nif escape")
check(pkgs[0].commit == "abc1234", "nif commit")

var tmp = ""
try:
  tmp = $createTempDir("nimk_lock_", "")
except:
  raiseAssert("temp dir")
let written = writeLock(tmp, "src", pkgs)
check(written.isOk, "write lock")
let back = readLock(tmp)
check(back.isOk, "read lock")
check(back.get(@[]).len == 2, "read two")

let m = parseManifestText("srcDir = \"src\"\nrequires \"file:///tmp/dep#abc1234\"\n", tmp / "app.nimble")
check(coversDirect(m, pkgs), "covers direct")
let m2 = parseManifestText("srcDir = \"src\"\nrequires \"file:///tmp/other#abc1234\"\n", tmp / "app.nimble")
check(not coversDirect(m2, pkgs), "misses other")
try:
  removeDir(path(tmp))
except:
  discard

echo "ok: " & $checks & " checks"