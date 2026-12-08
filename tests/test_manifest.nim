import std/[syncio, assertions, os, paths, dirs, tempfiles]
import nimk/manifest

{.feature: "assumeSync".}

var checks = 0
proc check(cond: bool; what: string) =
  inc checks
  if not cond:
    raiseAssert("FAIL: " & what)

let url = parseRequirement("https://github.com/nim-nation/vessel#v0.1.0")
check(url.name == "vessel", "url name")
check(url.url == "https://github.com/nim-nation/vessel", "url stem")
check(url.commit == "v0.1.0", "url commit")

let bare = parseRequirement("nim >= 0.6.5")
check(bare.name == "nim", "bare name")

let fileUrl = parseRequirement("file:///tmp/dep#abc1234")
check(fileUrl.name == "dep", "file url name")
check(fileUrl.url == "file:///tmp/dep", "file url stem")

check(deriveName("git@github.com:nim-nation/jot.git") == "jot", "git@ name")

let text = """
version = "0.2.0"
srcDir = "src"
requires "nim >= 0.6.5"
requires "https://github.com/nim-nation/vessel#v0.1.0"
requires "https://github.com/nim-nation/jot", "https://github.com/nim-nation/glyph"
"""
let m = parseManifestText(text, "/tmp/demo.nimble")
check(m.srcDir == "src", "srcDir")
check(m.version == "0.2.0", "version")
check(m.requires.len == 3, "requires count")
check(m.requires[0].name == "vessel", "requires order")

let full = parseManifestText("""
version = "0.3.0"
srcDir = "src"
bin = @["hello", "tool"]
binDir = "out"
backend = "cpp"
requires "nim >= 0.6.5"

task greet, "saluda"
task say, "dice hola", "echo hola"
task shout, "grita":
  exec "echo hola"
task show, "varios":
  echo "a", "b"
  echo "c"
task dynamic, "nimscript", "echo " & "hola"
task dynamicBlock, "nimscript":
  exec "echo " & "hola"
task discardOnly, "nada":
  discard
task trailing, "comentario", "echo hola" # trailing comment
task trailingBlock, "comentario":
  # comment before
  exec "echo hola" # trailing comment
  # comment after
task requiresPrefix, "sin requires":
  requiresSomething
requiresSomething "https://example.com/not-a-requirement"
when false:
  bin = @["bad"]
  srcDir = "bad"
  binDir = "bad"
  requires "not-a-dep"
  task bad, "bad":
    exec "echo bad"
task parenBad, "parentheses", ("echo hola")
task execBad, "exec inline", exec "echo hola"
task callBad, "call", foo("echo hola")
task extraBad, "extra", "echo hola", extra
""", "/tmp/full.nimble")
check(full.bins == @["hello", "tool"], "bin list")
check(full.binDir == "out", "binDir")
check(full.backend == "cpp", "backend")
check(full.srcDir == "src", "when cannot override top-level srcDir")
check(full.tasks.len == 14, "task count")
check(full.tasks[0].name == "greet", "bare task name")
check(full.tasks[0].description == "saluda", "bare task description")
check(full.tasks[0].kind == taskUnsupported, "bare task has no body")
check(full.tasks[1].kind == taskCommand, "inline task command")
check(full.tasks[1].body == "echo hola", "inline task body")
check(full.tasks[1].line == 9, "inline task line")
check(full.tasks[2].kind == taskCommand, "block task command")
check(full.tasks[2].body == "echo hola", "block task body")
check(full.tasks[4].kind == taskUnsupported, "two statements are unsupported")
check(full.tasks[5].kind == taskUnsupported, "dynamic inline task is unsupported")
check(full.tasks[6].kind == taskUnsupported, "dynamic block task is unsupported")
check(full.tasks[7].kind == taskCommand, "inline trailing comment ignored")
check(full.tasks[7].body == "echo hola", "inline trailing body")
check(full.tasks[8].kind == taskCommand, "block trailing comment ignored")
check(full.tasks[8].body == "echo hola", "block trailing body")
check(full.tasks[9].kind == taskUnsupported, "identifier starting with requires is not a requirement")
check(full.tasks[10].kind == taskUnsupported, "parenthesized inline command unsupported")
check(full.tasks[11].kind == taskUnsupported, "inline exec unsupported")
check(full.tasks[12].kind == taskUnsupported, "inline call unsupported")
check(full.tasks[13].kind == taskUnsupported, "extra inline argument unsupported")
check(full.requires.len == 0, "requires prefix is not a dependency")

var tmp = ""
try:
  tmp = $createTempDir("nimk_manifest_", "")
except:
  raiseAssert("temp dir")
let p = tmp / "demo.nimble"
try:
  writeFile(p, text)
except:
  raiseAssert("write manifest")
let added = appendRequire(p, "https://github.com/nim-nation/tome")
check(added.isOk and added.get(false), "append")
let added2 = appendRequire(p, "https://github.com/nim-nation/tome")
check(added2.isOk and not added2.get(true), "append idempotent")
let removed = removeRequire(p, "jot")
check(removed.isOk and removed.get(false), "remove")
let after = parseManifest(p).get(default(Manifest))
check(after.requires.len == 3, "remove keeps the rest")
try:
  removeDir(path(tmp))
except:
  discard

var dynamicBin = parseManifestText("bin = @[\"a\", name]\n", "dyn.nimble")
check(dynamicBin.bins.len == 0, "dynamic bin list rejected atomically")
dynamicBin = parseManifestText("bin = \"a\" & \"b\"\n", "dyn.nimble")
check(dynamicBin.bins.len == 0, "dynamic bin concatenation rejected")
dynamicBin = parseManifestText("bin = \"a\" & \"b\"\nbin = @[\"ok\"]\n", "dyn.nimble")
check(dynamicBin.bins == @["ok"], "later valid bin replaces dynamic value")
var multiline = parseManifestText("bin = @[\n  \"a\",\n  \"b\",\n]\n", "multi.nimble")
check(multiline.bins == @["a", "b"], "multiline bin list")
multiline = parseManifestText("bin = \"a\" &\n  \"b\"\nbin = @[\"ok\"]\n", "multi.nimble")
check(multiline.bins == @["ok"], "operator continuation is consumed")
var indented = parseManifestText("  bin = @[\"bad\"]\n  srcDir = \"bad\"\nbin = @[\"good\"]\n", "ind.nimble")
check(indented.bins == @["good"] and indented.srcDir == "", "indented top-level ignored")
var quoted = parseManifestText("bin = @[\"a#b\"] # comment\n", "q.nimble")
check(quoted.bins == @["a#b"], "hash inside bin string")
var reqPrefix = parseManifestText("requiresSomething \"x\"\nrequires \"y\"\n", "r.nimble")
check(reqPrefix.requires.len == 1 and reqPrefix.requires[0].name == "y",
      "requires prefix is not a requires declaration")

var semis = parseManifestText(
  "srcDir = \"src\";\n" &
  "bin = @[\"a\"];\n" &
  "requires \"x\";\n" &
  "task inline, \"d\", \"echo hi\";\n" &
  "task t, \"d\":\n  echo \"a\";\n", "semi.nimble")
check(semis.srcDir == "src", "semicolon srcDir")
check(semis.bins == @["a"], "semicolon bin")
check(semis.requires.len == 1 and semis.requires[0].name == "x",
      "semicolon requires")
check(semis.tasks.len == 2, "semicolon task count")
check(semis.tasks[0].kind == taskCommand and semis.tasks[0].body == "echo hi",
      "semicolon inline task")
check(semis.tasks[1].kind == taskEcho and semis.tasks[1].body == "a",
      "semicolon block task")
semis = parseManifestText("srcDir = \"a\" & \"b\";\n", "semi.nimble")
check(semis.srcDir == "", "semicolon does not make a dynamic expression valid")
semis = parseManifestText("bin = @[\"a\"]; \"b\"\n", "semi.nimble")
check(semis.bins.len == 0, "inner semicolon rejects bin")
semis = parseManifestText("requires \"x\"; \"y\"\n", "semi.nimble")
check(semis.requires.len == 0, "inner semicolon rejects requires")

echo "ok: " & $checks & " checks"