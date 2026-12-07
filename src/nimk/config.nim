## Effective configuration.
##
## There is no project config file. Per-package intent belongs to <pkg>.nimk;
## the CLI reads environment overrides (NIMK_TOOLCHAIN, NIMK_SKILLS_DIRS) and
## defaults. The token lives in the user config directory.

import std/[os, paths, dirs, envvars, result, strutils]
import ./errors

type
  Config* = object
    registry*: string
    defaultBackend*: string
    skillsDirs*: seq[string]
    skillsAuto*: bool
    tokenFile*: string

proc skillsDirsFromEnv(): seq[string] =
  ## `.agents/skills` is the destination. `NIMK_SKILLS_DIRS` (colon separated)
  ## exists for the rare project that also needs a shared or vendored dir.
  result = @[]
  let raw = getEnv("NIMK_SKILLS_DIRS")
  if raw.len == 0:
    return @[".agents/skills"]
  for part in raw.split(':'):
    let p = part.strip
    if p.len > 0:
      result.add p
  if result.len == 0:
    result = @[".agents/skills"]

proc defaultConfig*(): Config =
  Config(registry: "", defaultBackend: "pnak",
         skillsDirs: skillsDirsFromEnv(), skillsAuto: false,
         tokenFile: "~/.config/nimk/token")

proc configHome*(): string =
  let xdg = getEnv("XDG_CONFIG_HOME")
  if xdg.len > 0:
    result = xdg / "nimk"
  else:
    result = getEnv("HOME") / ".config" / "nimk"

proc tokenPath*(cfg: Config): string =
  $expandTilde(path(cfg.tokenFile))

proc hasManifest*(root: string): bool =
  try:
    for kind, p in walkDir(path(root), relative = true):
      let n = $p
      if kind == pcFile and (n.endsWith(".nimble") or n.endsWith(".nimk")) and
          n != "nimk.lock.nimble":
        return true
  except:
    discard
  false

proc findProjectRoot*(start: string): string =
  result = start
  try:
    var cur = path(start)
    if not isAbsolute(cur):
      cur = path(os.getCurrentDir()) / cur
    let origin = cur
    while true:
      if dirExists($(cur / path(".git"))) or hasManifest($cur):
        return $cur
      if isRootDir(cur):
        break
      let parent = parentDir(cur)
      if parent == cur:
        break
      cur = parent
    result = $origin
  except:
    result = start

proc loadConfig*(start: string): Result[Config, NimkError] =
  result = ok(defaultConfig())

proc renderConfig*(cfg: Config; root: string): string =
  result = ""
  result.add "registry = " & cfg.registry & "\n"
  result.add "defaultBackend = " & cfg.defaultBackend & "\n"
  result.add "skills.dirs = " & cfg.skillsDirs.join(", ") & "\n"
  result.add "skills.auto = " & $cfg.skillsAuto & "\n"
  result.add "auth.tokenFile = " & tokenPath(cfg) & "\n"
  result.add "projectRoot = " & root & "\n"