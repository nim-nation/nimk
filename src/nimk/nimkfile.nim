## <pkg>.nimk: a Nim-syntax manifest parsed by nifler and read through
## lattice's NIF-backed value model.
##
## <pkg>.nimk is the only source of intent. pnak still consumes a .nimble, so
## nimk renders one on the fly for every pnak call and removes it afterwards;
## `nimk nimble` writes it permanently when the project wants it on disk.
##
## Every top-level statement of the .nimk passes through to the generated
## .nimble (bin, skipDirs, task, ...), so .nimk accepts what .nimble accepts.
## The nimk-only keys are removed from the generated file: `name` (it comes
## from the file name) and `compiler` (nimk's toolchain selector).

import std/[os, paths, dirs, envvars, result, strutils, syncio, tempfiles]
import nifcore, nifcoreparse
import lattice
import ./[errors, manifest, process]

const
  nimkOnlyKeys* = ["name", "compiler"]
  defaultCompiler* = "nimony"

const
  ## nifler registers tag names as it parses, so ids are first-seen order,
  ## not a fixed enum. Read the names instead of casting ordinals.
  StmtsTag = "stmts"
  AsgnTag = "asgn"
  CmdTag = "cmd"
  CallTag = "call"
  PrefixTag = "prefix"
  BracketTag = "bracket"
  ParTag = "par"
  InfixTag = "infix"
  TupTag = "tup"

type
  PreparedManifest* = object
    source*: string
    ## Manifest that pnak reads: <pkg>.nimble, or the .nimble itself.
    nimble*: string
    manifest*: Manifest
    ## True while nimk is holding an on-the-fly .nimble that has to go away.
    exposed*: bool
    existed*: bool
    backup*: string

proc nodeTag(n: Cursor): string =
  if n.kind == TagLit:
    let tp = n.tags
    if tp != nil:
      return tp.tagName(n.cursorTagId)
  ""

proc niflerPath(): string =
  let env = getEnv("NIMK_TOOLCHAIN")
  if env.len > 0:
    let p = env / "nifler"
    if fileExists(p): return p
    let e = env / "nifler".addFileExt(ExeExt)
    if fileExists(e): return e
  findExe("nifler")

proc readStr(n: var Cursor; dest: var string): bool =
  result = n.kind == StrLit
  if result:
    dest = strVal(n)
    inc n

proc addAsgn(m: var Manifest; key, value: string) =
  case key
  of "name": m.name = value
  of "version": m.version = value
  of "author": m.author = value
  of "description": m.description = value
  of "license": m.license = value
  of "srcDir": m.srcDir = value
  of "binDir": m.binDir = value
  of "backend": m.backend = value
  of "compiler": m.compiler = value
  else: discard

proc readLiteralStrings(n: var Cursor; dest: var seq[string]): bool =
  ## Read a string literal or a bracket array (optionally behind `@`).
  ## Anything dynamic is reported as false instead of being half-read.
  if n.kind == StrLit:
    dest.add strVal(n)
    inc n
    return true
  if n.kind != TagLit:
    n.skip
    return false
  if n.nodeTag == BracketTag:
    var ok = true
    n.loopInto:
      if n.kind == StrLit:
        dest.add strVal(n)
        inc n
      else:
        ok = false
        n.skip
    return ok
  if n.nodeTag == PrefixTag:
    # `@["a", "b"]` is a prefix `@` node around a bracket array.
    var isAt = false
    n.into:
      if n.kind == Ident and strVal(n) == "@":
        isAt = true
        inc n
      if isAt:
        if not readLiteralStrings(n, dest):
          isAt = false
      else:
        while n.hasMore:
          n.skip
    return isAt
  n.skip
  false

proc clearAsgn(m: var Manifest; key: string) =
  case key
  of "name": m.name = ""
  of "version": m.version = ""
  of "author": m.author = ""
  of "description": m.description = ""
  of "license": m.license = ""
  of "srcDir": m.srcDir = ""
  of "binDir": m.binDir = ""
  of "backend": m.backend = ""
  of "compiler": m.compiler = ""
  else: discard

proc readAsgnValue(n: var Cursor; m: var Manifest; key: string) =
  if key == "bin":
    # Assignment replaces the previous value, and a dynamic expression must
    # never leave a partially extracted list behind.
    var values: seq[string] = @[]
    if readLiteralStrings(n, values):
      m.bins = values
    else:
      m.bins = @[]
  elif n.kind == StrLit:
    var value = ""
    if readStr(n, value):
      m.addAsgn(key, value)
    else:
      m.clearAsgn(key)
  else:
    m.clearAsgn(key)
    n.skip
  # A NIF statement is exactly one value. If anything trails it (a malformed
  # tail or a malformed `task`), the assignment must not be half-applied.
  if n.hasMore:
    if key == "bin":
      m.bins = @[]
    else:
      m.clearAsgn(key)
    while n.hasMore:
      n.skip

proc readStringGroup(n: var Cursor; values: var seq[string]): bool =
  ## One string literal, or a parenthesized/tupled group of string literals.
  if n.kind == StrLit:
    values.add strVal(n)
    inc n
    return true
  if n.kind == TagLit and n.nodeTag == ParTag:
    var ok = true
    n.loopInto:
      if not readStringGroup(n, values):
        ok = false
    return ok
  n.skip
  false

proc readTaskOperands(n: var Cursor; values: var seq[string]): bool =
  ## Read the operands of an `echo`/`exec` command or call. Direct operands
  ## are comma-separated arguments; a `(cmd ...)` child would be a nested
  ## command and is rejected rather than silently flattened.
  var ok = true
  while n.hasMore:
    if not readStringGroup(n, values):
      ok = false
  ok

proc applyTaskExpr(n: var Cursor; t: var Task; allowBareLiteral: bool): bool =
  ## Consume one task expression and classify it without evaluating NimScript.
  if n.kind == StrLit:
    if allowBareLiteral:
      t.kind = taskCommand
      t.body = strVal(n)
    inc n
    return allowBareLiteral
  if n.kind != TagLit:
    n.skip
    return false
  case n.nodeTag
  of CmdTag, CallTag:
    var head = ""
    var values: seq[string] = @[]
    var ok = true
    n.into:
      if n.kind == Ident:
        head = strVal(n)
        inc n
      else:
        ok = false
        n.skip
      if not readTaskOperands(n, values):
        ok = false
    if ok and head == "exec" and values.len == 1:
      t.kind = taskCommand
      t.body = values[0]
      return true
    if ok and head == "echo" and values.len > 0:
      t.kind = taskEcho
      for v in values:
        t.body.add v
      return true
    return false
  else:
    n.skip
    return false

proc readTaskBody(n: var Cursor; t: var Task) =
  ## The body of a task is a `(stmts ...)` node. Only a single `exec "..."`
  ## or `echo "..."` statement has an unambiguous argv/echo meaning.
  var statements = 0
  n.loopInto:
    inc statements
    if statements > 1:
      t.kind = taskUnsupported
      t.body = ""
      n.skip
      continue
    if not applyTaskExpr(n, t, false):
      t.kind = taskUnsupported
      t.body = ""

proc readTask(n: var Cursor): Task =
  result = Task(line: int(rawLineInfo(n).line))
  n.into:
    inc n # `task`
    if n.kind == Ident:
      let info = rawLineInfo(n)
      if info.isValid:
        result.line = int(info.line)
      result.name = strVal(n)
      inc n
    else:
      n.skip
    if n.kind == StrLit:
      result.description = strVal(n)
      inc n
    else:
      # Malformed tails such as `task t, "d" extra, "echo"` must not
      # reinterpret a later string as the command.
      result.kind = taskUnsupported
      while n.hasMore:
        n.skip
      return
    if not n.hasMore:
      result.kind = taskUnsupported
    elif n.kind == TagLit and n.nodeTag == StmtsTag:
      readTaskBody(n, result)
    else:
      # nimble's third argument is an inline command literal. Calls,
      # parenthesized expressions and arbitrary NimScript are not.
      if n.kind == StrLit:
        result.kind = taskCommand
        result.body = strVal(n)
        inc n
      else:
        result.kind = taskUnsupported
        n.skip
      if n.hasMore:
        result.kind = taskUnsupported
        result.body = ""
      while n.hasMore:
        n.skip

proc parseNimkBuffer(buf: var TokenBuf; path: string): Manifest =
  result = Manifest(path: path, isNimk: true)
  let (_, nm, _) = splitFile(path(path))
  result.name = $nm
  var n = beginRead(buf)
  if n.kind != TagLit or n.nodeTag != StmtsTag:
    return
  n.loopInto:
    if n.kind != TagLit:
      n.skip
      continue
    case n.nodeTag
    of AsgnTag:
      n.into:
        if n.kind == Ident:
          let key = strVal(n)
          inc n
          readAsgnValue(n, result, key)
        else:
          n.skip
    of CmdTag, CallTag:
      var probe = n
      inc probe
      if probe.kind == Ident and strVal(probe) == "requires":
        var specs: seq[string] = @[]
        var onlyStrings = true
        n.into:
          inc n
          while n.hasMore:
            if n.kind == StrLit:
              specs.add strVal(n)
              inc n
            else:
              onlyStrings = false
              n.skip
        if onlyStrings:
          for spec in specs:
            var r = parseRequirement(spec)
            if r.name == "nim":
              result.compilerRequirement = r.spec
            elif r.name.len > 0:
              result.requires.add r
      elif probe.kind == Ident and strVal(probe) == "task":
        result.tasks.add readTask(n)
      else:
        n.skip
    else:
      n.skip

proc readLattice(m: Manifest): Manifest =
  ## Round-trip the manifest through lattice so .nimk uses one value model.
  let b = initValueBuilder(filename = m.path)
  b.objectStart()
  b.field("name"):
    b.put(m.name)
  b.field("version"):
    b.put(m.version)
  b.field("author"):
    b.put(m.author)
  b.field("description"):
    b.put(m.description)
  b.field("license"):
    b.put(m.license)
  b.field("srcDir"):
    b.put(m.srcDir)
  b.field("binDir"):
    b.put(m.binDir)
  b.field("backend"):
    b.put(m.backend)
  b.field("compiler"):
    b.put(m.compiler)
  b.field("bins"):
    b.arrayStart()
    for bin in m.bins:
      b.put(bin)
    b.arrayEnd()
  b.field("tasks"):
    b.arrayStart()
    for t in m.tasks:
      b.objectStart()
      b.field("name"):
        b.put(t.name)
      b.field("description"):
        b.put(t.description)
      b.field("kind"):
        b.put(int64(ord(t.kind)))
      b.field("body"):
        b.put(t.body)
      b.field("line"):
        b.put(int64(t.line))
      b.objectEnd()
    b.arrayEnd()
  b.field("requires"):
    b.arrayStart()
    for r in m.requires:
      b.put(r.spec)
    b.arrayEnd()
  b.objectEnd()
  let root = b.finish()
  result = m
  result.name = root{"name"}.getStr(m.name)
  result.version = root{"version"}.getStr(m.version)
  result.author = root{"author"}.getStr(m.author)
  result.description = root{"description"}.getStr(m.description)
  result.license = root{"license"}.getStr(m.license)
  result.srcDir = root{"srcDir"}.getStr(m.srcDir)
  result.binDir = root{"binDir"}.getStr(m.binDir)
  result.backend = root{"backend"}.getStr(m.backend)
  result.compiler = root{"compiler"}.getStr(m.compiler)
  result.bins = @[]
  for el in elements(root{"bins"}):
    let bin = el.getStr("")
    if bin.len > 0:
      result.bins.add bin
  result.tasks = @[]
  for el in elements(root{"tasks"}):
    var t = Task()
    t.name = el{"name"}.getStr("")
    t.description = el{"description"}.getStr("")
    let k = el{"kind"}.getInt(0)
    if k >= int64(ord(low(TaskKind))) and k <= int64(ord(high(TaskKind))):
      t.kind = TaskKind(k)
    t.body = el{"body"}.getStr("")
    t.line = int(el{"line"}.getInt(0))
    if t.name.len > 0:
      result.tasks.add t
  result.requires = @[]
  for el in elements(root{"requires"}):
    let spec = el.getStr("")
    if spec.len > 0:
      result.requires.add parseRequirement(spec)

proc parseNimk*(path: string): Result[Manifest, NimkError] =
  let nifler = niflerPath()
  if nifler.len == 0:
    return err(userError("nifler not found; set NIMK_TOOLCHAIN or put it on PATH"))
  var tmp = ""
  try:
    tmp = $createTempDir("nimk_", "")
  except:
    return err(userError("cannot create a temp directory"))
  let outNif = tmp / "manifest.nif"
  let run = runProcess(nifler, @["parse", path, outNif], "", quiet = true)
  if run.code != 0:
    try:
      removeDir(path(tmp))
    except:
      discard
    return err(userError("nifler rejected " & path & ": " & run.output.strip))
  var buf: TokenBuf
  try:
    buf = parseFromFile(outNif, denseLineInfo = true)
  except:
    try:
      removeDir(path(tmp))
    except:
      discard
    return err(userError("cannot read the NIF produced from " & path))
  try:
    removeDir(path(tmp))
  except:
    discard
  result = ok(readLattice(parseNimkBuffer(buf, path)))

proc loadManifest*(path: string): Result[Manifest, NimkError] =
  if path.endsWith(".nimk"):
    parseNimk(path)
  else:
    parseManifest(path)

proc nimblePathFor*(nimkPath: string): string =
  if nimkPath.endsWith(".nimk"):
    nimkPath[0 ..< nimkPath.len - 5] & ".nimble"
  else:
    nimkPath

func isBoilerplate(line, sourceName, nimbleName: string): bool =
  ## Only the two exact comment lines `nimk init` writes are noise. A user
  ## comment such as `# nimk notes` or `# app.nimk: notes` is real content.
  line == "# " & sourceName & ": manifest intent." or
    line == "# nimk renders " & nimbleName &
           " on the fly for pnak; `nimk nimble` writes it next to this file."

func isTopLevelKey(line, key: string): bool =
  # Indented `name`/`compiler` lines belong to a task body and pass through.
  if line.len == 0 or line[0] in {' ', '\t'}:
    return false
  if line.len <= key.len or not line.startsWith(key):
    return false
  let rest = line[key.len .. line.len - 1].strip
  rest.startsWith("=") or rest.startsWith(":")

func renderNimbleText*(source: string; text: string): string =
  ## Every top-level statement except the nimk-only keys, verbatim.
  let sourceName = $extractFilename(path(source))
  let nimbleName =
    if source.endsWith(".nimk"):
      sourceName[0 ..< sourceName.len - 5] & ".nimble"
    else:
      sourceName
  result = "# Generated from " & sourceName &
           " by nimk. Do not edit; run `nimk nimble` to refresh.\n"
  for line in text.splitLines():
    var drop = isBoilerplate(line, sourceName, nimbleName)
    for key in nimkOnlyKeys:
      if isTopLevelKey(line, key):
        drop = true
    if drop:
      continue
    result.add line
    result.add "\n"
  while result.len > 0 and result[result.len - 1] == '\n':
    result.setLen(result.len - 1)
  result.add '\n'

proc renderNimble*(nimkPath: string): Result[string, NimkError] =
  var text = ""
  try:
    text = readFile(nimkPath)
  except:
    return err(userError("cannot read " & nimkPath))
  result = ok(renderNimbleText(nimkPath, text))

proc writeNimble*(nimkPath: string): Result[string, NimkError] =
  ## Persist <pkg>.nimble next to <pkg>.nimk (the `nimk nimble` command).
  let rendered = renderNimble(nimkPath)
  if rendered.isErr:
    return err(rendered.error(userError("cannot render .nimble")))
  let target = nimblePathFor(nimkPath)
  try:
    writeFile(target, rendered.get(""))
  except:
    return err(userError("cannot write " & target))
  result = ok(target)

proc prepareManifest*(path: string): Result[PreparedManifest, NimkError] =
  ## Parse the manifest. Nothing is written: use `exposeNimble` before pnak.
  if not path.endsWith(".nimk"):
    let m = parseManifest(path)
    if m.isErr:
      return err(m.error(userError("cannot read " & path)))
    return ok(PreparedManifest(source: path, nimble: path,
                               manifest: m.get(default(Manifest))))
  let m = parseNimk(path)
  if m.isErr:
    return err(m.error(userError("cannot read " & path)))
  result = ok(PreparedManifest(source: path, nimble: nimblePathFor(path),
                               manifest: m.get(default(Manifest))))

proc exposeNimble*(pm: var PreparedManifest): Result[bool, NimkError] =
  ## Put a .nimble in place for one pnak run. `cleanupNimble` undoes it.
  if not pm.source.endsWith(".nimk"):
    return ok(false)
  let rendered = renderNimble(pm.source)
  if rendered.isErr:
    return err(rendered.error(userError("cannot render .nimble")))
  let text = rendered.get("")
  try:
    if fileExists(pm.nimble):
      pm.backup = readFile(pm.nimble)
      pm.existed = true
      if pm.backup == text:
        pm.existed = false
        pm.backup = ""
        return ok(false)
    writeFile(pm.nimble, text)
    pm.exposed = true
  except:
    return err(userError("cannot write " & pm.nimble))
  result = ok(true)

proc cleanupNimble*(pm: PreparedManifest) =
  if not pm.exposed:
    return
  try:
    if pm.existed:
      writeFile(pm.nimble, pm.backup)
    else:
      removeFile(path(pm.nimble))
  except:
    discard

proc writeNimk*(path: string; m: Manifest): Result[bool, NimkError] =
  var text = "# " & $extractFilename(path(path)) & ": manifest intent.\n"
  text.add "# nimk renders " & $extractFilename(path(nimblePathFor(path))) &
           " on the fly for pnak; `nimk nimble` writes it next to this file.\n"
  if m.name.len > 0: text.add "name = " & escape(m.name) & "\n"
  if m.version.len > 0: text.add "version = " & escape(m.version) & "\n"
  if m.author.len > 0: text.add "author = " & escape(m.author) & "\n"
  if m.description.len > 0: text.add "description = " & escape(m.description) & "\n"
  if m.license.len > 0: text.add "license = " & escape(m.license) & "\n"
  if m.srcDir.len > 0: text.add "srcDir = " & escape(m.srcDir) & "\n"
  if m.compiler.len > 0: text.add "compiler = " & escape(m.compiler) & "\n"
  if m.compilerRequirement.len > 0 or m.requires.len > 0:
    text.add "\n"
  if m.compilerRequirement.len > 0:
    text.add "requires " & escape(m.compilerRequirement) & "\n"
  for r in m.requires:
    text.add "requires " & escape(r.spec) & "\n"
  try:
    writeFile(path, text)
    result = ok(true)
  except:
    result = err(userError("cannot write " & path))