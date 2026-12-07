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

echo "ok: " & $checks & " checks"