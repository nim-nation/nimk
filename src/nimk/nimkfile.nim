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

type
  NimkTag = enum
    StmtsT = (0, "stmts")
    AsgnT = (1, "asgn")
    CmdT = (2, "cmd")
    CallT = (3, "call")

  PreparedManifest* = object
    source*: string
    ## Manifest that pnak reads: <pkg>.nimble, or the .nimble itself.
    nimble*: string
    manifest*: Manifest
    ## True while nimk is holding an on-the-fly .nimble that has to go away.
    exposed*: bool
    existed*: bool
    backup*: string

func tagId(k: NimkTag): TagId = TagId(uint32(k) + 1'u32)
func nimkTag(n: Cursor): NimkTag =
  cast[NimkTag](uint32(n.cursorTagId) - 1'u32)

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
  of "binDir": m.srcDir = value
  of "compiler": m.compiler = value
  else: discard

proc parseNimkBuffer(buf: var TokenBuf; path: string): Manifest =
  result = Manifest(path: path, isNimk: true)
  let (_, nm, _) = splitFile(path(path))
  result.name = $nm
  var n = beginRead(buf)
  if n.kind != TagLit or n.nimkTag != StmtsT:
    return
  n.loopInto:
    if n.kind != TagLit:
      n.skip
      continue
    case n.nimkTag
    of AsgnT:
      n.into:
        if n.kind == Ident:
          let key = strVal(n)
          inc n
          if n.kind == StrLit:
            var value = ""
            if readStr(n, value):
              result.addAsgn(key, value)
          else:
            n.skip
        else:
          n.skip
    of CmdT, CallT:
      var probe = n
      inc probe
      if probe.kind == Ident and strVal(probe) == "requires":
        n.into:
          inc n
          while n.hasMore:
            var spec = ""
            if readStr(n, spec):
              var r = parseRequirement(spec)
              if r.name == "nim":
                result.compilerRequirement = r.spec
              elif r.name.len > 0:
                result.requires.add r
            else:
              n.skip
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
  b.field("compiler"):
    b.put(m.compiler)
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
  result.compiler = root{"compiler"}.getStr(m.compiler)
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
    buf = parseFromFile(outNif, sharedTags = createTags[NimkTag]())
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

func isBoilerplate(line, sourceName: string): bool =
  ## The two comment lines `nimk init` writes are noise in the artifact.
  let t = line.strip
  t.startsWith("# " & sourceName & ":") or t.startsWith("# nimk ")

func isTopLevelKey(line, key: string): bool =
  let t = line.strip
  if t.len <= key.len or not t.startsWith(key):
    return false
  let rest = t[key.len .. t.len - 1].strip
  rest.startsWith("=") or rest.startsWith(":")

func renderNimbleText*(source: string; text: string): string =
  ## Every top-level statement except the nimk-only keys, verbatim.
  let sourceName = $extractFilename(path(source))
  result = "# Generated from " & sourceName &
           " by nimk. Do not edit; run `nimk nimble` to refresh.\n"
  for line in text.splitLines():
    var drop = isBoilerplate(line, sourceName)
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