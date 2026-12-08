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
binDir = "bin"

task hello, "say hi", "echo hi"
task greet, "saluda":
  echo "hola", "mundo"
task dynamic, "nimscript":
  exec "echo " & "hola"
task dynamicInline, "nimscript", "echo " & "hola"
task parenBad, "parentheses", ("echo hola")
task execBad, "exec inline", exec "echo hola"
task callBad, "call", foo("echo hola")
task extraBad, "extra", "echo hola", extra
task renderBody, "render preservation":
  name = "nested data"
  compiler = "nested data"
  echo "x"
  # app.nimk: user comment
  # nimk user comment
task withComments, "comments":
  # explanatory comment
  echo "x" # trailing comment
  # trailing comment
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
check(mm.bins == @["app"], "bins")
check(mm.binDir == "bin", "binDir")
check(mm.tasks[0].name == "hello", "inline task name")
check(mm.tasks[0].kind == taskCommand, "inline task kind")
check(mm.tasks[0].body == "echo hi", "inline task body")
check(mm.tasks[1].kind == taskEcho, "block echo kind")
check(mm.tasks[1].body == "holamundo", "block echo concatenates")
check(mm.tasks[2].kind == taskUnsupported, "dynamic task unsupported")
check(mm.tasks[2].line == 18, "task line")
check(mm.tasks[3].kind == taskUnsupported, "dynamic inline task unsupported")
check(mm.tasks[4].kind == taskUnsupported, "parenthesized inline task unsupported")
check(mm.tasks[5].kind == taskUnsupported, "inline exec task unsupported")
check(mm.tasks[6].kind == taskUnsupported, "inline call task unsupported")
check(mm.tasks[7].kind == taskUnsupported, "extra inline task argument unsupported")
check(mm.tasks.len == 10, "ten tasks")
check(mm.tasks[8].kind == taskUnsupported, "nested assignments are still a body")
check(mm.tasks[9].kind == taskEcho, "comments leave a single echo")
check(mm.tasks[9].body == "x", "trailing comment not part of echo")

# Rendering: nimble content passes through, nimk-only keys do not.
let rendered = renderNimble(src)
check(rendered.isOk, "render nimble")
let body = rendered.get("")
check(body.startsWith("# Generated from app.nimk"), "header")
check(body.contains("bin = @[\"app\"]"), "bin passes through")
check(body.contains("task hello"), "task passes through")
check(body.contains("task greet"), "block task passes through")
check(body.contains("task dynamic"), "dynamic task passes through")
check(body.contains("binDir = \"bin\""), "binDir is not mistaken for the name key")
check(body.contains("requires \"https://github.com/nim-nation/lattice\""), "requires")
check(not body.contains("\ncompiler ="), "compiler stripped")
check(not body.contains("\nname ="), "name stripped")
check(body.contains("  name = \"nested data\""), "nested name preserved")
check(body.contains("  compiler = \"nested data\""), "nested compiler preserved")
check(body.contains("  # app.nimk: user comment"), "nested user comment preserved")
check(body.contains("  # nimk user comment"), "nested nimk comment preserved")
check(body.contains("task renderBody"), "render task preserved")
check(body.contains("echo \"x\" # trailing comment"), "trailing comment preserved")
check(body.endsWith("\n") and not body.endsWith("\n\n"), "one trailing newline")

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

# Editing a .nimk is the same text edit as a .nimble.
check(appendRequire(src, "https://example.com/extra").get(false), "appendRequire")
let afterAdd = parseNimk(src)
check(afterAdd.isOk and afterAdd.get(default(Manifest)).requires.len == 2, "requires after add")
check(renderNimble(src).get("").contains("https://example.com/extra"), "render after add")
check(removeRequire(src, "extra").get(false), "removeRequire")
check(parseNimk(src).get(default(Manifest)).requires.len == 1, "requires after remove")

# Permanent .nimble/.nimk parity for every supported task shape. Both
# manifests are parsed from the same text, so kind/body/line must agree.
var parityText = """
bin = @["app"]
when false:
  bin = @["bad"]
  srcDir = "bad"
  binDir = "bad"
  requires "not-a-dep"
  task bad, "bad":
    exec "echo bad"
task inline, "literal", "echo hi"
task inlineSemi, "literal", "echo semi";
task cmd, "command":
  echo "a" "b"
task tup, "tuple":
  echo ("a", "b")
task call, "call":
  echo("a", "b")
task nested, "nested tuple":
  echo "a", ("b", "c")
task exec1, "exec":
  exec "echo x"
task exec2, "exec call":
  exec("echo x")
task wrap, "wrapped":
  (echo "x")
task wrap2, "double wrapped":
  ((echo "x"))
task nestedCmd, "nested command":
  echo("a" "b")
task group, "group":
  echo("a", ("b"))
task tupleNested, "nested tuple":
  echo("a", ("b", "c"))
task paren, "paren":
  echo ("a")
task paren2, "double paren":
  echo (("a"))
task continuation, "continuation":
  echo "a",
    "b"
task callContinuation, "call continuation":
  echo("a",
       "b")
task semicolon, "semicolon":
  echo "a";
task raw, "raw":
  echo r"raw"
"""
# The triple-quoted task body cannot be written inside the triple-quoted
# fixture; append it as a separate piece.
parityText.add "task triple, \"triple\":\n  echo \"\"\"triple\"\"\"\n"
parityText.add """
task adjacent, "adjacent":
  echo "a", "b" "c"
task valid, "valid":
  echo "a", ("b")
task two, "two":
  echo "a"; echo "b"
task nothing, "nothing":
  discard
task empty, "empty":
  echo()
task execMany, "exec many":
  exec("a", "b")
task parenBad, "parentheses", ("echo hola")
task execBad, "exec inline", exec "echo hola"
task callBad, "call", foo("echo hola")
task extraBad, "extra", "echo hola", extra
"""
let nimblePath = tmp / "parity.nimble"
let nimkPath = tmp / "parity.nimk"
try:
  writeFile(nimblePath, parityText)
  writeFile(nimkPath, parityText)
except:
  raiseAssert("write parity manifests")
let nimbleManifest = parseManifest(nimblePath).get(default(Manifest))
let nimkManifest = parseNimk(nimkPath).get(default(Manifest))
check(nimbleManifest.bins == @["app"] and nimkManifest.bins == @["app"],
      "parity bins")
check(nimbleManifest.srcDir == "" and nimkManifest.srcDir == "",
      "parity when false cannot set srcDir")
check(nimbleManifest.binDir == "" and nimkManifest.binDir == "",
      "parity when false cannot set binDir")
check(nimbleManifest.requires.len == 0 and nimkManifest.requires.len == 0,
      "parity when false cannot add requires")
check(nimbleManifest.tasks.len == nimkManifest.tasks.len, "parity task count")
for i in 0 ..< min(nimbleManifest.tasks.len, nimkManifest.tasks.len):
  let a = nimbleManifest.tasks[i]
  let b = nimkManifest.tasks[i]
  check(a.name == b.name and a.kind == b.kind and a.body == b.body and
        a.line == b.line, "parity task " & a.name)
var expected: seq[string] = @[]
for t in nimkManifest.tasks:
  let kind = case t.kind
             of taskCommand: "command"
             of taskEcho: "echo"
             of taskUnsupported: "unsupported"
  expected.add t.name & "|" & kind & "|" & t.body
check(expected == @[
  "inline|command|echo hi",
  "inlineSemi|command|echo semi",
  "cmd|unsupported|",
  "tup|unsupported|",
  "call|echo|ab",
  "nested|unsupported|",
  "exec1|command|echo x",
  "exec2|command|echo x",
  "wrap|unsupported|",
  "wrap2|unsupported|",
  "nestedCmd|unsupported|",
  "group|echo|ab",
  "tupleNested|unsupported|",
  "paren|echo|a",
  "paren2|echo|a",
  "continuation|echo|ab",
  "callContinuation|echo|ab",
  "semicolon|echo|a",
  "raw|unsupported|",
  "triple|unsupported|",
  "adjacent|unsupported|",
  "valid|echo|ab",
  "two|unsupported|",
  "nothing|unsupported|",
  "empty|unsupported|",
  "execMany|unsupported|",
  "parenBad|unsupported|",
  "execBad|unsupported|",
  "callBad|unsupported|",
  "extraBad|unsupported|"
], "complete accepted/rejected task matrix")

# A plain nimble would not care, but the compiler key must default to empty so
# doctor can fall back to "nimony" instead of inventing a value.
let plain = tmp / "plain.nimk"
try:
  writeFile(plain, "version = \"0.1.0\"\n")
except:
  raiseAssert("write plain")
check(parseNimk(plain).get(default(Manifest)).compiler == "", "compiler defaults to empty")

# The documented example has to stay valid.
let example = "examples/hello/hello.nimk"
check(fileExists(example), "example exists")
let ex = parseNimk(example)
check(ex.isOk, "example parses")
check(renderNimble(example).get("").contains("srcDir = \"src\""), "example renders")

try:
  removeDir(path(tmp))
except:
  discard

echo "ok: " & $checks & " checks"