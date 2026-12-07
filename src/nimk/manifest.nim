## A deliberately small .nimble reader/editor.
##
## pnak parses .nimble with nifler. nimk only needs the `requires` lines and
## `srcDir` to edit manifests and to write/validate its lock. Dynamic requires
## (a `for` loop generating them) are out of scope and are reported as such.

import std/[os, paths, dirs, result, strutils, syncio]
import ./errors

type
  Requirement* = object
    spec*: string
    url*: string
    name*: string
    commit*: string
    line*: int

  Manifest* = object
    path*: string
    name*: string
    version*: string
    author*: string
    description*: string
    license*: string
    srcDir*: string
    ## nimk-only: "nimony" (default) or "nim". Never copied to .nimble.
    compiler*: string
    compilerRequirement*: string
    isNimk*: bool
    requires*: seq[Requirement]

  Quoted = object
    value: string
    start: int
    finish: int

func isUrl*(s: string): bool =
  s.find("://") >= 0 or s.startsWith("git@") or s.startsWith("file:")

func deriveName*(spec: string): string =
  var u = spec
  let hash = u.find('#')
  if hash >= 0:
    u = u[0 ..< hash]
  let space = u.find({' ', '\t'})
  if space >= 0:
    u = u[0 ..< space]
  while u.len > 0 and u.endsWith("/"):
    u.setLen(u.len - 1)
  let slash = u.rfind('/')
  if slash >= 0:
    u = u[slash + 1 .. u.len - 1]
  elif u.startsWith("git@"):
    let colon = u.rfind(':')
    if colon >= 0:
      u = u[colon + 1 .. u.len - 1]
  if u.endsWith(".git"):
    u.setLen(u.len - 4)
  if u.len == 0:
    u = "package"
  u

proc parseRequirement*(spec: string): Requirement =
  result = Requirement()
  let s = spec.strip
  result.spec = s
  let sp = s.find({' ', '\t'})
  let head = if sp >= 0: s[0 ..< sp] else: s
  let hash = head.find('#')
  let stem = if hash >= 0: head[0 ..< hash] else: head
  if hash >= 0 and hash + 1 < head.len:
    result.commit = head[hash + 1 .. head.len - 1]
  if isUrl(stem):
    result.url = stem
    result.name = deriveName(stem)
  else:
    result.name = if stem.len > 0: stem else: "package"

proc scanQuoted(line: string): seq[Quoted] =
  result = @[]
  var i = 0
  while i < line.len:
    if line[i] == '"':
      let start = i
      inc i
      var v = ""
      while i < line.len:
        let c = line[i]
        if c == '\\' and i + 1 < line.len:
          let n = line[i + 1]
          case n
          of 'n': v.add '\n'
          of 't': v.add '\t'
          of 'r': v.add '\r'
          of '"': v.add '"'
          of '\\': v.add '\\'
          else: v.add n
          i += 2
        elif c == '"':
          inc i
          break
        else:
          v.add c
          inc i
      result.add Quoted(value: v, start: start, finish: i)
    else:
      inc i

proc parseManifestText*(text, p: string): Manifest =
  result = Manifest(path: p)
  let (_, nm, _) = splitFile(path(p))
  result.name = $nm
  let lines = text.splitLines()
  for i in 0 ..< lines.len:
    let line = lines[i]
    let t = line.strip
    if t.len == 0:
      continue
    if t.startsWith("requires"):
      for q in scanQuoted(line):
        var r = parseRequirement(q.value)
        if r.name == "nim":
          result.compilerRequirement = r.spec
        elif r.name.len > 0:
          r.line = i + 1
          result.requires.add r
    elif t.startsWith("srcDir"):
      let qs = scanQuoted(line)
      if qs.len > 0:
        result.srcDir = qs[0].value
    elif t.startsWith("version") and result.version.len == 0:
      let eq = t.find('=')
      if eq >= 0:
        let qs = scanQuoted(t[eq + 1 .. t.len - 1])
        if qs.len > 0:
          result.version = qs[0].value
    elif t.startsWith("author") and result.author.len == 0:
      let qs = scanQuoted(t)
      if qs.len > 0: result.author = qs[0].value
    elif t.startsWith("description") and result.description.len == 0:
      let qs = scanQuoted(t)
      if qs.len > 0: result.description = qs[0].value
    elif t.startsWith("license") and result.license.len == 0:
      let qs = scanQuoted(t)
      if qs.len > 0: result.license = qs[0].value

proc parseManifest*(p: string): Result[Manifest, NimkError] =
  try:
    let text = readFile(p)
    result = ok(parseManifestText(text, p))
  except:
    result = err(userError("cannot read manifest " & p))

proc findManifest*(root: string): Result[string, NimkError] =
  try:
    var nimkFiles: seq[string] = @[]
    var nimbleFiles: seq[string] = @[]
    for kind, p in walkDir(path(root), relative = true):
      let n = $p
      if kind != pcFile:
        continue
      if n.endsWith(".nimk") and n != "nimk.lock.nimk":
        nimkFiles.add joinPath(root, n)
      elif n.endsWith(".nimble") and n != "nimk.lock.nimble":
        nimbleFiles.add joinPath(root, n)
    if nimkFiles.len == 1:
      return ok(nimkFiles[0])
    if nimkFiles.len > 1:
      return err(userError("multiple .nimk manifests in " & root))
    if nimbleFiles.len == 0:
      result = err(userError("no .nimk or .nimble manifest in " & root))
    elif nimbleFiles.len > 1:
      result = err(userError("multiple .nimble manifests in " & root & "; use a single root manifest"))
    else:
      result = ok(nimbleFiles[0])
  except:
    result = err(userError("cannot scan " & root))

proc appendRequire*(p, spec: string): Result[bool, NimkError] =
  try:
    let text = readFile(p)
    let m = parseManifestText(text, p)
    for r in m.requires:
      if r.spec == spec:
        return ok(false)
      if deriveName(spec) == r.name:
        return err(conflictError("package " & deriveName(spec) &
                                 " is already required as " & r.spec))
    var updated = text
    if updated.len > 0 and not updated.endsWith("\n"):
      updated.add '\n'
    updated.add "requires " & escape(spec) & "\n"
    writeFile(p, updated)
    result = ok(true)
  except:
    result = err(userError("cannot edit " & p))

proc removeRequire*(p, name: string): Result[bool, NimkError] =
  try:
    let text = readFile(p)
    let lines = text.splitLines()
    var keptLines: seq[string] = @[]
    var changed = false
    for line in lines:
      let t = line.strip
      if not t.startsWith("requires"):
        keptLines.add line
        continue
      let qs = scanQuoted(line)
      var keep: seq[Quoted] = @[]
      var removed = false
      for q in qs:
        if deriveName(q.value) == name:
          removed = true
        else:
          keep.add q
      if not removed:
        keptLines.add line
      elif keep.len == 0:
        changed = true
      else:
        var indent = ""
        for c in line:
          if c == ' ' or c == '\t': indent.add c
          else: break
        var rebuilt = indent & "requires "
        for j in 0 ..< keep.len:
          if j > 0: rebuilt.add ", "
          rebuilt.add escape(keep[j].value)
        keptLines.add rebuilt
        changed = true
    if changed:
      var text2 = keptLines.join("\n")
      if text2.len > 0 and not text2.endsWith("\n"):
        text2.add '\n'
      writeFile(p, text2)
    result = ok(changed)
  except:
    result = err(userError("cannot edit " & p))

proc directNames*(m: Manifest): seq[string] =
  result = @[]
  for r in m.requires:
    if r.name.len > 0:
      result.add r.name