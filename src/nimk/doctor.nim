## Diagnostics for `nimk doctor`.

import std/[os, paths, result, strutils, syncio]
import std/files
import ./[config, toolchain, manifest, nimkfile, lock, skills, errors]

proc doctorLines*(root: string; cfg: Config;
                  tc: Result[Toolchain, NimkError]): seq[string] =
  result = @[]
  result.add "project: " & root
  if tc.isOk:
    let t = tc.get(Toolchain())
    result.add "toolchain: " & t.binDir
    result.add "pnak: " & t.pnak & " (" & versionLine(t.pnak) & ")"
    let v = checkPnakVersion(t)
    if v.isErr:
      result.add "pnak version: " & $v.error(toolError("too old"))
    else:
      result.add "pnak version: ok"
    result.add "nifler: " & t.nifler
    if t.nimony.len > 0:
      result.add "nimony: " & t.nimony & " (" & versionLine(t.nimony) & ")"
    else:
      result.add "nimony: not found (pnak-only commands still work)"
  else:
    result.add "toolchain: " & $tc.error(userError("unavailable"))
  let git = findExe("git")
  result.add "git: " & (if git.len > 0: git else: "not found")
  let m = findManifest(root)
  if m.isOk:
    let mf = loadManifest(m.get(""))
    if mf.isOk:
      let mm = mf.get(default(Manifest))
      result.add "manifest: " & mm.path & " (" & $mm.requires.len & " requires)"
      if mm.srcDir.len > 0:
        result.add "srcDir: " & mm.srcDir
      if mm.isNimk:
        let comp = if mm.compiler.len > 0: mm.compiler else: defaultCompiler
        if comp == defaultCompiler:
          result.add "compiler: " & comp
        else:
          result.add "compiler: " & comp & " (only " & defaultCompiler &
                     " is supported in this release)"
        let target = nimblePathFor(mm.path)
        if not fileExists(target):
          result.add "nimble: rendered on demand (not on disk)"
        else:
          var current = ""
          try:
            current = readFile(target)
          except:
            discard
          let rendered = renderNimble(mm.path)
          if rendered.isOk and rendered.get("") == current:
            result.add "nimble: on disk, up to date"
          else:
            result.add "nimble: stale on disk (nimk still renders on demand)"
    else:
      result.add "manifest: " & m.get("") & " (" & $mf.error(userError("invalid")) & ")"
  else:
    result.add "manifest: " & $m.error(userError("missing"))
  if fileExists(root / "pnak.nif"):
    result.add "pnak.nif: present (unsafe: fetch would drop srcDir; use nimk lock)"
  else:
    result.add "pnak.nif: absent"
  let sl = readSkillLock(root)
  if sl.isOk:
    let lock = sl.get(SkillLock())
    result.add "skill lock: " & $lock.entries.len & " entries"
    var issues = 0
    for dir in cfg.skillsDirs:
      let v = verifySkills(root, dir, lock)
      if v.isOk:
        issues += v.get(@[]).len
    result.add "skills: " & $issues & " issue(s)"
  else:
    result.add "skill lock: " & $sl.error(userError("unreadable"))
  let probe = root / ".nimk-doctor.tmp"
  if tryWriteFile(probe, "ok\n"):
    result.add "write: ok"
    try:
      removeFile(path(probe))
    except:
      discard
  else:
    result.add "write: denied"