import std/[syncio, assertions, strutils]
import nimk/config

{.feature: "assumeSync".}

var checks = 0
proc check(cond: bool; what: string) =
  inc checks
  if not cond:
    raiseAssert("FAIL: " & what)

check(skillsDirsFrom("") == @[DefaultSkillsDir], "empty falls back")
check(skillsDirsFrom("  :  ") == @[DefaultSkillsDir], "blank entries fall back")
check(skillsDirsFrom("vendor/skills") == @["vendor/skills"], "single dir")
check(skillsDirsFrom("vendor/skills:tools/skills") == @["vendor/skills", "tools/skills"],
      "colon separated")
check(skillsDirsFrom("a/skills::b/skills") == @["a/skills", "b/skills"],
      "empty middle entry is skipped")

let shown = renderConfig(defaultConfig(), "/tmp/project")
check(shown.contains("skills.dirs = "), "config shows the destination")
check(shown.contains("projectRoot = /tmp/project"), "config shows the root")

echo "ok: " & $checks & " checks"