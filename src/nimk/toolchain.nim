## Locate nimony, pnak and nifler.
##
## pnak resolves nifler relative to its own bin directory, so the two must sit
## together. nimony is checked by doctor; pnak-only commands do not need it.

import std/[os, paths, envvars, result, strutils, syncio]
import ./[errors, config, process]

type
  Toolchain* = object
    binDir*: string
    nimony*: string
    pnak*: string
    nifler*: string

func firstLine(s: string): string =
  let nl = s.find('\n')
  if nl >= 0: s[0 ..< nl] else: s

proc versionLine*(exe: string): string =
  if exe.len == 0 or not fileExists(exe):
    return ""
  let r = runProcess(exe, @["--version"], ".", quiet = true)
  firstLine(r.output).strip

proc exeIn(dir, name: string): string =
  let plain = dir / name
  if fileExists(plain):
    return plain
  dir / name.addFileExt(ExeExt)

proc resolveToolchain*(): Result[Toolchain, NimkError] =
  var dir = getEnv("NIMK_TOOLCHAIN")
  var pnak = ""
  var nifler = ""
  var nimony = ""
  if dir.len > 0:
    try:
      dir = $absolutePath(path(dir))
    except:
      discard
    pnak = exeIn(dir, "pnak")
    nifler = exeIn(dir, "nifler")
    nimony = exeIn(dir, "nimony")
  else:
    pnak = findExe("pnak")
    if pnak.len == 0:
      return err(toolError("pnak not found on PATH; set NIMK_TOOLCHAIN"))
    dir = $parentDir(path(pnak))
    nifler = exeIn(dir, "nifler")
    nimony = findExe("nimony")
  if not fileExists(pnak):
    return err(toolError("pnak not found in " & dir))
  if not fileExists(nifler):
    return err(toolError("nifler not found next to pnak in " & dir &
                         " (pnak parses .nimble through nifler)"))
  result = ok(Toolchain(binDir: dir, nimony: nimony, pnak: pnak, nifler: nifler))

proc resolveNimony*(): Result[Toolchain, NimkError] =
  ## Compiler lookup for build/run. pnak is deliberately not required: `nimk
  ## build` only needs nimony (and nifler when the manifest is .nimk).
  var dir = getEnv("NIMK_TOOLCHAIN")
  if dir.len > 0:
    try:
      dir = $absolutePath(path(dir))
    except:
      discard
    let nimony = exeIn(dir, "nimony")
    if fileExists(nimony):
      return ok(Toolchain(binDir: dir, nimony: nimony))
    return err(toolError("nimony not found in " & dir))
  let nimony = findExe("nimony")
  if nimony.len == 0:
    return err(toolError("nimony not found on PATH; set NIMK_TOOLCHAIN"))
  result = ok(Toolchain(binDir: $parentDir(path(nimony)), nimony: nimony))

proc parseVersion(s: string): tuple[major, minor, patch: int] =
  result = (0, 0, 0)
  let parts = s.split('.')
  if parts.len < 2:
    return (0, 0, 0)
  try:
    result.major = parseInt(parts[0])
    result.minor = parseInt(parts[1])
    if parts.len > 2:
      let tail = parts[2]
      var digits = ""
      for c in tail:
        if c >= '0' and c <= '9': digits.add c
        else: break
      if digits.len > 0:
        result.patch = parseInt(digits)
  except:
    result = (0, 0, 0)

proc checkPnakVersion*(tc: Toolchain): Result[string, NimkError] =
  let v = versionLine(tc.pnak)
  if v.len == 0:
    return err(toolError("pnak --version produced no output"))
  let parsed = parseVersion(v)
  if parsed.major == 0 and parsed.minor == 0:
    return err(toolError("cannot parse pnak version: " & v))
  if parsed.major == 0 and parsed.minor < 1:
    return err(toolError("pnak " & v & " is too old; need >= 0.1.0"))
  result = ok(v)