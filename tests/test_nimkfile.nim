import std/[syncio, assertions, os, paths, dirs, tempfiles, strutils]
import nimk/manifest
import nimk/nimkfile

{.feature: "assumeSync".}

var checks = 0
proc check(cond: bool; what: string) =
  inc checks
  if not cond:
    raiseAssert("FAIL: " & what)

proc slurp(p: string): string =
  ## readFile raises in Nimony; keep the checks readable.
  try:
    result = readFile(p)
  except:
    result = ""

var tmp = ""
try:
  tmp = $createTempDir("nimk_nimk_", "")
except:
  raiseAssert("temp dir")

let src = tmp / "app.nimk"
let text = """
name = "app"
version = "0.1.0"
author = "nim-nation"
description = "demo"
license = "MIT"
srcDir = "src"
compiler = "nimony"

requires "nim >= 0.6.5"
requires "https://github.com/nim-nation/lattice"

bin = @["app"]

task hello, "say hi", "echo hi"
"""
try:
  writeFile(src, text)
except:
  raiseAssert("write nimk")

let m = parseNimk(src)
check(m.isOk, "parse nimk")
let mm = m.get(default(Manifest))
check(mm.name == "app", "name")
check(mm.version == "0.1.0", "version")
check(mm.srcDir == "src", "srcDir")
check(mm.compiler == "nimony", "compiler")
check(mm.compilerRequirement == "nim >= 0.6.5", "nim requirement")
check(mm.requires.len == 1, "one dependency")
check(mm.requires[0].name == "lattice", "dependency name")

# Rendering: nimble content passes through, nimk-only keys do not.
let rendered = renderNimble(src)
check(rendered.isOk, "render nimble")
let body = rendered.get("")
check(body.startsWith("# Generated from app.nimk"), "header")
check(body.contains("bin = @[\"app\"]"), "bin passes through")
check(body.contains("task hello"), "task passes through")
check(body.contains("requires \"https://github.com/nim-nation/lattice\""), "requires")
check(not body.contains("compiler ="), "compiler stripped")
check(not body.contains("\nname ="), "name stripped")

# prepareManifest parses but writes nothing.
let prep = prepareManifest(src)
check(prep.isOk, "prepare")
var pm = prep.get(PreparedManifest())
check(pm.nimble.endsWith(".nimble"), "nimble path")
check(pm.source.endsWith(".nimk"), "source path")
check(not fileExists(pm.nimble), "prepare leaves no file")

# exposeNimble materializes it and cleanupNimble removes it again.
let exposed = exposeNimble(pm)
check(exposed.isOk and exposed.get(false), "expose writes")
check(fileExists(pm.nimble), "exposed file exists")
let nm = parseManifest(pm.nimble)
check(nm.isOk, "parse generated")
let gen = nm.get(default(Manifest))
check(gen.srcDir == "src", "generated srcDir")
check(gen.compilerRequirement == "nim >= 0.6.5", "generated nim")
check(gen.requires.len == 1, "generated dep count")
cleanupNimble(pm)
check(not fileExists(pm.nimble), "cleanup removes the file")

# An existing .nimble is restored, not deleted.
try:
  writeFile(pm.nimble, "# hand written\nversion = \"9.9.9\"\n")
except:
  raiseAssert("seed nimble")
var pm2 = prep.get(PreparedManifest())
let exposed2 = exposeNimble(pm2)
check(exposed2.isOk and exposed2.get(false), "expose over existing")
check(slurp(pm2.nimble).contains("Generated from app.nimk"), "overwritten")
cleanupNimble(pm2)
check(slurp(pm2.nimble).contains("# hand written"), "backup restored")

# `nimk nimble` writes the file permanently.
let written = writeNimble(src)
check(written.isOk, "write nimble")
check(fileExists(written.get("")), "written file")
check(slurp(written.get("")).contains("bin = @[\"app\"]"), "written content")

try:
  removeDir(path(tmp))
except:
  discard

echo "ok: " & $checks & " checks"