import std/[syncio, assertions, envvars, strutils]
import nimk/config

{.feature: "assumeSync".}

var checks = 0
proc check(cond: bool; what: string) =
  inc checks
  if not cond:
    raiseAssert("FAIL: " & what)

proc setEnv(k, v: string) =
  try:
    putEnv(k, v)
  except:
    raiseAssert("putEnv " & k)

setEnv("NIMK_SKILLS_DIRS", "")
check(defaultConfig().skillsDirs == @[".agents/skills"], "default is .agents/skills")

setEnv("NIMK_SKILLS_DIRS", "vendor/skills:tools/skills")
check(defaultConfig().skillsDirs == @["vendor/skills", "tools/skills"], "env list")

setEnv("NIMK_SKILLS_DIRS", "  :  ")
check(defaultConfig().skillsDirs == @[".agents/skills"], "blank entries fall back")

setEnv("NIMK_SKILLS_DIRS", "")
let shown = renderConfig(defaultConfig(), "/tmp/project")
check(shown.contains("skills.dirs = .agents/skills"), "config shows the destination")
check(shown.contains("projectRoot = /tmp/project"), "config shows the root")

echo "ok: " & $checks & " checks"