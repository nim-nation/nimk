## nimk command dispatch.

import std/[os, paths, dirs, files, result, strutils, syncio, terminal, times, algorithm]
import std/[cmdline, tables]
import std/random
import ./[errors, config, toolchain, manifest, nimkfile, lock, skills, process, doctor, build]

const
  NimkVersion* = "0.1.0"

type
  Options* = object
    json*: bool
    quiet*: bool
    yes*: bool
    noSkills*: bool
    skills*: bool
    force*: bool
    dryRun*: bool
    offline*: bool
    deep*: bool
    link*: bool
    check*: bool
    release*: bool
    backend*: string
    binDir*: string
    jobs*: string
    depsDir*: string
    rest*: seq[string]
    compilerArgs*: seq[string]
    afterDash*: seq[string]

  Parsed* = object
    opts*: Options
    command*: string

  Context* = object
    root*: string
    cfg*: Config
    opts*: Options
    tc*: Result[Toolchain, NimkError]

  Reporter = object
    opts*: Options
    command*: string
    warnings*: seq[string]

proc jsonEscape(s: string): string =
  result = "\""
  for c in s:
    case c
    of '"': result.add "\\\""
    of '\\': result.add "\\\\"
    of '\n': result.add "\\n"
    of '\r': result.add "\\r"
    of '\t': result.add "\\t"
    else: result.add c
  result.add "\""

proc jstr(s: string): string = jsonEscape(s)

func jbool(b: bool): string =
  if b:
    "true"
  else:
    "false"

proc jsonArgs(args: openArray[string]): string =
  result = "["
  for i in 0 ..< args.len:
    if i > 0:
      result.add ","
    result.add jstr(args[i])
  result.add "]"

func configuredDirs(cfg: Config): seq[string] =
  if cfg.skillsDirs.len > 0: cfg.skillsDirs else: @[".agents/skills"]

proc info(r: var Reporter; msg: string) =
  if not r.opts.json and not r.opts.quiet:
    echo msg
    # Child processes inherit stdout/stderr. Flush nimk's status line before
    # spawning so it is not reordered behind the program output.
    flushFile(stdout)
proc warn(r: var Reporter; msg: string) =
  r.warnings.add msg
  if not r.opts.json:
    stderr.writeLine("warning: " & msg)

proc readTextFile(p: string): Result[string, NimkError] =
  try:
    result = ok(readFile(p))
  except:
    result = err(userError("cannot read " & p))

proc warningsJson(r: Reporter): string =
  result = "["
  for i in 0 ..< r.warnings.len:
    if i > 0: result.add ","
    result.add jstr(r.warnings[i])
  result.add "]"

proc success(r: var Reporter; data: string) =
  if r.opts.json:
    echo "{\"ok\":true,\"command\":" & jstr(r.command) &
         ",\"data\":" & data & ",\"warnings\":" & warningsJson(r) & "}"

proc parseArgs*(args: seq[string]): Result[Parsed, NimkError] =
  var p = Parsed()
  var i = 0
  while i < args.len:
    let a = args[i]
    if a == "--":
      var j = i + 1
      while j < args.len:
        p.opts.afterDash.add args[j]
        inc j
      i = args.len
      continue
    elif a == "--json": p.opts.json = true
    elif a == "--quiet": p.opts.quiet = true
    elif a == "--yes": p.opts.yes = true
    elif a == "--no-skills": p.opts.noSkills = true
    elif a == "--skills": p.opts.skills = true
    elif a == "--force": p.opts.force = true
    elif a == "--dry-run": p.opts.dryRun = true
    elif a == "--offline": p.opts.offline = true
    elif a == "--deep": p.opts.deep = true
    elif a == "--link": p.opts.link = true
    elif a == "--check": p.opts.check = true
    elif a == "--release": p.opts.release = true
    elif a.startsWith("--backend="):
      if a.len > 10: p.opts.backend = a[10 .. a.len - 1]
      else: return err(usageError("--backend needs a value"))
    elif a == "--backend":
      inc i
      if i >= args.len: return err(usageError("--backend needs a value"))
      p.opts.backend = args[i]
    elif a.startsWith("--bin-dir="):
      if a.len > 10: p.opts.binDir = a[10 .. a.len - 1]
      else: return err(usageError("--bin-dir needs a value"))
    elif a == "--bin-dir":
      inc i
      if i >= args.len: return err(usageError("--bin-dir needs a value"))
      p.opts.binDir = args[i]
    elif a == "--help" or a == "-h":
      p.command = "help"
    elif a == "--version" or a == "-V":
      p.command = "version"
    elif a.startsWith("--jobs="):
      if a.len > 7: p.opts.jobs = a[7 .. a.len - 1]
    elif a == "--jobs":
      inc i
      if i >= args.len: return err(usageError("--jobs needs a value"))
      p.opts.jobs = args[i]
    elif a.startsWith("--deps-dir="):
      if a.len > 11: p.opts.depsDir = a[11 .. a.len - 1]
    elif a == "--deps-dir":
      inc i
      if i >= args.len: return err(usageError("--deps-dir needs a value"))
      p.opts.depsDir = args[i]
    elif p.command in ["build", "run"] and a.startsWith("-"):
      # Compiler options belong to nimony, e.g. nimk build -d:release.
      p.opts.compilerArgs.add a
    elif p.command == "task" and p.opts.rest.len > 0 and a.startsWith("-"):
      # Once the task name is known, the rest is the task's argv.
      p.opts.rest.add a
    elif a.startsWith("-"):
      return err(usageError("unknown flag " & a))
    else:
      if p.command.len == 0:
        p.command = a
      else:
        p.opts.rest.add a
    inc i
  if p.command notin ["build", "run", "task"]:
    for a in p.opts.afterDash:
      p.opts.rest.add a
    p.opts.afterDash = @[]
  result = ok(p)

proc requireToolchain(ctx: Context): Result[Toolchain, NimkError] =
  if ctx.tc.isOk:
    return ctx.tc
  ctx.tc

proc runPnak(ctx: Context; args: seq[string];
             r: var Reporter): Result[RunResult, NimkError] =
  let tc = requireToolchain(ctx)
  if tc.isErr:
    return err(tc.error(toolError("toolchain unavailable")))
  let t = tc.get(Toolchain())
  let shown = displayCommand(t.pnak, args)
  if ctx.opts.dryRun:
    r.info("would run: " & shown)
  else:
    r.info("$ " & shown)
  let run = runProcess(t.pnak, args, ctx.root,
                       quiet = ctx.opts.quiet or ctx.opts.json,
                       dryRun = ctx.opts.dryRun)
  if run.code != 0:
    var detail = ""
    if run.output.len > 0:
      detail = ": " & run.output.strip
    return err(toolError("pnak failed with exit " & $run.code & detail))
  result = ok(run)

proc pnakCommon(ctx: Context; args: var seq[string]) =
  if ctx.opts.offline: args.add "--offline"
  if ctx.opts.deep: args.add "--deep"
  if ctx.opts.jobs.len > 0: args.add "--parallel:" & ctx.opts.jobs
  if ctx.opts.depsDir.len > 0: args.add "--depsdir:" & ctx.opts.depsDir

proc checkNoPnakNif(ctx: Context; what: string): Result[bool, NimkError] =
  let p = ctx.root / "pnak.nif"
  if fileExists(p) and not ctx.opts.force:
    return err(userError(what & ": pnak.nif takes precedence over the manifest and " &
                         "drops srcDir from nimony.paths; remove it or use --force"))
  result = ok(true)

func cleanRel(s: string): string =
  result = s.strip
  while result.startsWith("./"):
    result = result[2 .. result.len - 1]
  while result.len > 0 and result.endsWith("/"):
    result.setLen(result.len - 1)

proc checkPaths(ctx: Context; manifestPath: string): Result[bool, NimkError] =
  if ctx.opts.dryRun:
    return ok(true)
  let m = loadManifest(manifestPath)
  if m.isErr:
    return err(m.error(userError("cannot read manifest")))
  let mm = m.get(default(Manifest))
  if mm.srcDir.len == 0:
    return ok(true)
  let pathsFile = ctx.root / "nimony.paths"
  if not fileExists(pathsFile):
    return err(toolError("pnak did not write " & pathsFile))
  var found = false
  try:
    for raw in lines(pathsFile):
      if cleanRel(raw) == cleanRel(mm.srcDir):
        found = true
        break
  except:
    return err(toolError("cannot read " & pathsFile))
  if not found:
    return err(toolError("nimony.paths lost srcDir " & mm.srcDir.escape &
                         "; remove pnak.nif and re-run"))
  result = ok(true)

proc doFetch(ctx: Context; manifestPath: string;
             r: var Reporter): Result[bool, NimkError] =
  var source = manifestPath
  var target = manifestPath
  var prep = PreparedManifest()
  if manifestPath.len > 0:
    let prepared = prepareManifest(manifestPath)
    if prepared.isErr:
      return err(prepared.error(userError("cannot prepare manifest")))
    prep = prepared.get(PreparedManifest())
    source = prep.source
    target = prep.nimble
    if not ctx.opts.dryRun:
      let exposed = exposeNimble(prep)
      if exposed.isErr:
        return err(exposed.error(userError("cannot prepare .nimble")))
  var args: seq[string] = @["fetch"]
  if target.len > 0:
    args.add target
  pnakCommon(ctx, args)
  let run = runPnak(ctx, args, r)
  cleanupNimble(prep)
  if run.isErr:
    return err(run.error(toolError("fetch failed")))
  checkPaths(ctx, source)

proc doLock(ctx: Context; manifestPath: string; checkOnly: bool;
            r: var Reporter): Result[string, NimkError] =
  let prepared = prepareManifest(manifestPath)
  if prepared.isErr:
    return err(prepared.error(userError("cannot read manifest")))
  var pm = prepared.get(PreparedManifest())
  let mm = pm.manifest
  if checkOnly:
    let current = lockIsCurrent(ctx.root, mm)
    if current.isErr:
      return err(current.error(verifyError("lock check failed")))
    if not current.get(false):
      return err(verifyError("lock is out of date with " & manifestPath))
    return ok("{\"current\":true}")
  let nif = ctx.root / "pnak.nif"
  if fileExists(nif) and not ctx.opts.force:
    return err(userError("pnak.nif exists; remove it or use --force (it would override the manifest)"))
  if not ctx.opts.dryRun:
    let exposed = exposeNimble(pm)
    if exposed.isErr:
      return err(exposed.error(userError("cannot prepare .nimble")))
  var args: seq[string] = @["pin", pm.nimble]
  pnakCommon(ctx, args)
  let run = runPnak(ctx, args, r)
  if run.isErr:
    cleanupNimble(pm)
    return err(run.error(toolError("pin failed")))
  if ctx.opts.dryRun:
    cleanupNimble(pm)
    return ok("{\"dryRun\":true}")
  let text = readTextFile(nif)
  cleanupNimble(pm)
  if text.isErr:
    return err(text.error(toolError("pnak pin did not write pnak.nif")))
  let parsed = parsePnakNif(text.get(""), nif)
  if parsed.isErr:
    return err(parsed.error(toolError("bad pnak.nif")))
  let pkgs = parsed.get(@[])
  for p in pkgs:
    if p.url.startsWith("file:"):
      r.warn("lock includes local path " & p.url & " (not portable)")
  let written = writeLock(ctx.root, mm.srcDir, pkgs)
  if written.isErr:
    return err(written.error(userError("cannot write lock")))
  try:
    removeFile(path(nif))
  except:
    return err(userError("cannot remove " & nif))
  result = ok("{\"packages\":" & $pkgs.len & ",\"path\":" &
              jstr(lockPath(ctx.root)) & "}")

proc confirm(question: string): bool =
  stderr.write(question & " [y/N] ")
  var line = ""
  if not stdin.readLine(line):
    return false
  let t = line.strip.toLowerAscii
  t == "y" or t == "yes"

proc lockHashMatches(root, skillsDir, id: string;
                     e: SkillLockEntry): bool =
  let dest = root / skillsDir / id
  if not dirExists(dest):
    return false
  let h = hashTree(dest)
  h.isOk and h.get(TreeHash()).hash == e.hash

proc putSkillEntry(lock: var SkillLock; root, pkg, id, hash: string) =
  let src = packageSource(root, pkg)
  lock.entries[id] = SkillLockEntry(package: pkg, source: src,
                                    path: "skills/" & id, hash: hash,
                                    installedAt: nowIso())

proc installSkillsFor(ctx: Context; pkg: string; force: bool;
                      r: var Reporter): Result[int, NimkError] =
  if ctx.opts.noSkills:
    return ok(0)
  let pkgDir = packageDir(ctx.root, pkg)
  if not dirExists(pkgDir):
    return ok(0)
  let scanned = scanSkills(pkgDir, pkg)
  if scanned.isErr:
    return err(scanned.error(userError("cannot scan skills of " & pkg)))
  let list = scanned.get(@[])
  if list.len == 0:
    return ok(0)
  var lock = readSkillLock(ctx.root)
  if lock.isErr:
    return err(lock.error(userError("cannot read skill lock")))
  var lk = lock.get(SkillLock())
  var installed = 0
  var processed = 0
  let dirs = configuredDirs(ctx.cfg)
  for dir in dirs:
    if isIgnored(ctx.root, dir):
      r.warn(dir & " is gitignored; installed skills will not be committed")
  for s in list:
    let shadowOpen = ctx.root / ".opencode" / "skills" / s.id
    let shadowClaude = ctx.root / ".claude" / "skills" / s.id
    if dirExists(shadowOpen):
      r.warn("skill " & s.id & " is shadowed by .opencode/skills/" & s.id)
    if dirExists(shadowClaude):
      r.warn("skill " & s.id & " is shadowed by .claude/skills/" & s.id)
    var yes = ctx.opts.skills
    if not yes and not ctx.opts.noSkills and not ctx.opts.yes and isatty(stdin):
      yes = confirm("install skill " & s.id & " from " & pkg & "?")
    if not yes:
      continue
    if lk.entries.hasKey(s.id) and
        lk.entries.getOrDefault(s.id, SkillLockEntry()).package != pkg and not force:
      return err(conflictError("skill " & s.id & " is already provided by " &
                               lk.entries.getOrDefault(s.id, SkillLockEntry()).package))
    inc processed
    var skillForce = force
    if lk.entries.hasKey(s.id):
      for dir in dirs:
        if lockHashMatches(ctx.root, dir, s.id, lk.entries.getOrDefault(s.id, SkillLockEntry())):
          skillForce = true
    var lastHash = ""
    var anyChanged = false
    for dir in dirs:
      let outcome = installSkill(ctx.root, dir, s.path, s.id, skillForce,
                                 ctx.opts.dryRun)
      if outcome.isErr:
        return err(outcome.error(conflictError("cannot install " & s.id)))
      lastHash = outcome.get(InstallOutcome()).hash
      if outcome.get(InstallOutcome()).changed:
        anyChanged = true
    if anyChanged:
      inc installed
      if ctx.opts.dryRun:
        r.info("would install " & s.id & " from " & pkg)
      else:
        r.info("installed " & s.id & " from " & pkg)
    putSkillEntry(lk, ctx.root, pkg, s.id, lastHash)
  if processed > 0 and not ctx.opts.dryRun:
    let written = writeSkillLock(ctx.root, lk)
    if written.isErr:
      return err(written.error(userError("cannot write skill lock")))
  result = ok(installed)

proc pathSpec(target: string): string =
  if isUrl(target):
    return target
  if target.startsWith("~") or target.startsWith("/") or
      target.startsWith("./") or target.startsWith("../") or target.contains("/"):
    try:
      var resolved = $expandTilde(path(target))
      if not resolved.startsWith("/"):
        resolved = $absolutePath(path(resolved))
      return "file://" & resolved
    except:
      return target
  target

proc cmdAdd(ctx: Context; r: var Reporter): Result[string, NimkError] =
  if ctx.opts.rest.len != 1:
    return err(usageError("usage: nimk add <git-url|path> [--link]"))
  let noNif = checkNoPnakNif(ctx, "add")
  if noNif.isErr:
    return err(noNif.error(userError("cannot add")))
  let mpath = findManifest(ctx.root)
  if mpath.isErr:
    return err(mpath.error(userError("cannot add")))
  let spec = pathSpec(ctx.opts.rest[0])
  if not isUrl(spec) and not spec.startsWith("file:"):
    return err(userError("bare package names arrive with Nimkeep; use a git URL or a path"))
  let name = deriveName(spec)
  if ctx.opts.link and isUrl(ctx.opts.rest[0]):
    return err(userError("--link takes a local path, not a URL"))
  if ctx.opts.dryRun:
    r.info("would add " & spec)
    return ok("{\"package\":" & jstr(name) & ",\"spec\":" & jstr(spec) & ",\"dryRun\":true}")
  if ctx.opts.link:
    var target = ctx.opts.rest[0]
    try:
      target = $expandTilde(path(target))
      if not target.startsWith("/"):
        target = $absolutePath(path(target))
    except:
      return err(userError("cannot resolve link target " & ctx.opts.rest[0]))
    if not dirExists(target):
      return err(userError("link target does not exist: " & target))
    let depsDir = ctx.root / "deps"
    try:
      createDir(path(depsDir))
      writeFile(joinPath(depsDir, name), target & "\n")
    except:
      return err(userError("cannot write link " & joinPath(depsDir, name)))
  let original = readTextFile(mpath.get(""))
  if original.isErr:
    return err(original.error(userError("cannot read manifest")))
  let added = appendRequire(mpath.get(""), spec)
  if added.isErr:
    return err(added.error(userError("cannot update manifest")))
  let fetched = doFetch(ctx, mpath.get(""), r)
  if fetched.isErr:
    try:
      writeFile(mpath.get(""), original.get(""))
    except:
      discard
    return err(fetched.error(toolError("add failed; manifest restored")))
  if fileExists(lockPath(ctx.root)) and not ctx.opts.dryRun:
    let locked = doLock(ctx, mpath.get(""), false, r)
    if locked.isErr:
      return err(locked.error(userError("manifest updated but lock failed")))
  if not ctx.opts.dryRun:
    let skills = installSkillsFor(ctx, name, ctx.opts.force, r)
    if skills.isErr:
      return err(skills.error(conflictError("dependency installed but skills failed")))
  result = ok("{\"package\":" & jstr(name) & ",\"spec\":" & jstr(spec) & "}")

proc cmdRemove(ctx: Context; r: var Reporter): Result[string, NimkError] =
  if ctx.opts.rest.len != 1:
    return err(usageError("usage: nimk remove <name>"))
  let name = ctx.opts.rest[0]
  if ctx.opts.dryRun:
    r.info("would remove " & name)
    return ok("{\"package\":" & jstr(name) & ",\"dryRun\":true}")
  let noNif = checkNoPnakNif(ctx, "remove")
  if noNif.isErr:
    return err(noNif.error(userError("cannot remove")))
  let mpath = findManifest(ctx.root)
  if mpath.isErr:
    return err(mpath.error(userError("cannot remove")))
  let original = readTextFile(mpath.get(""))
  if original.isErr:
    return err(original.error(userError("cannot read manifest")))
  let removed = removeRequire(mpath.get(""), name)
  if removed.isErr:
    return err(removed.error(userError("cannot update manifest")))
  if not removed.get(false):
    return err(userError("package " & name & " is not in " & mpath.get("")))
  let fetched = doFetch(ctx, mpath.get(""), r)
  if fetched.isErr:
    try:
      writeFile(mpath.get(""), original.get(""))
    except:
      discard
    return err(fetched.error(toolError("remove failed; manifest restored")))
  if fileExists(lockPath(ctx.root)) and not ctx.opts.dryRun:
    let locked = doLock(ctx, mpath.get(""), false, r)
    if locked.isErr:
      return err(locked.error(userError("dependency removed but lock failed")))
  if ctx.opts.skills and not ctx.opts.dryRun:
    let sl = readSkillLock(ctx.root)
    if sl.isOk:
      var lk = sl.get(SkillLock())
      var ids: seq[string] = @[]
      for id, e in lk.entries:
        if e.package == name:
          ids.add id
      for id in ids:
        for dir in configuredDirs(ctx.cfg):
          discard removeSkill(ctx.root, dir, id, lk.entries.getOrDefault(id, SkillLockEntry()).hash, ctx.opts.force, ctx.opts.dryRun)
        lk.entries.del id
      discard writeSkillLock(ctx.root, lk)
  result = ok("{\"package\":" & jstr(name) & "}")

proc cmdInstall(ctx: Context; r: var Reporter): Result[string, NimkError] =
  let noNif = checkNoPnakNif(ctx, "install")
  if noNif.isErr:
    return err(noNif.error(userError("cannot install")))
  let mpath = findManifest(ctx.root)
  if mpath.isErr:
    return err(mpath.error(userError("cannot install")))
  let usingLock = fileExists(lockPath(ctx.root))
  let target = if usingLock: lockPath(ctx.root) else: mpath.get("")
  if usingLock and not ctx.opts.dryRun:
    let current = lockIsCurrent(ctx.root, loadManifest(mpath.get("")).get(default(Manifest)))
    if current.isOk and not current.get(false):
      r.warn("nimk.lock.nimble is out of date with " & mpath.get("") & "; run `nimk lock`")
  let fetched = doFetch(ctx, target, r)
  if fetched.isErr:
    return err(fetched.error(toolError("install failed")))
  if not ctx.opts.dryRun:
    let mf = loadManifest(mpath.get(""))
    if mf.isOk:
      for name in directNames(mf.get(default(Manifest))):
        let skills = installSkillsFor(ctx, name, ctx.opts.force, r)
        if skills.isErr:
          return err(skills.error(conflictError("skills failed for " & name)))
  result = ok("{\"manifest\":" & jstr(mpath.get("")) & ",\"lock\":" &
              jbool(usingLock) & "}")

proc cmdLock(ctx: Context; r: var Reporter): Result[string, NimkError] =
  let mpath = findManifest(ctx.root)
  if mpath.isErr:
    return err(mpath.error(userError("cannot lock")))
  doLock(ctx, mpath.get(""), ctx.opts.check, r)

proc cmdSkills(ctx: Context; r: var Reporter): Result[string, NimkError] =
  if ctx.opts.rest.len == 0:
    return err(usageError("usage: nimk skills list|install|remove|verify|update ..."))
  let sub = ctx.opts.rest[0]
  let dirs = configuredDirs(ctx.cfg)
  if sub == "list":
    if ctx.opts.rest.len != 2:
      return err(usageError("usage: nimk skills list <pkg>"))
    let pkg = ctx.opts.rest[1]
    let pkgDir = packageDir(ctx.root, pkg)
    if not dirExists(pkgDir):
      return err(userError("package " & pkg & " is not installed"))
    let scanned = scanSkills(pkgDir, pkg)
    if scanned.isErr:
      return err(scanned.error(userError("cannot list skills")))
    let list = scanned.get(@[])
    var data = "{\"skills\":["
    for i in 0 ..< list.len:
      if i > 0: data.add ","
      r.info(list[i].id & "  " & list[i].meta.description)
      data.add "{\"id\":" & jstr(list[i].id) & ",\"description\":" &
               jstr(list[i].meta.description) & "}"
    data.add "]}"
    return ok(data)
  if sub == "install":
    if ctx.opts.rest.len != 2:
      return err(usageError("usage: nimk skills install <pkg>"))
    let pkg = ctx.opts.rest[1]
    for dir in dirs:
      if isIgnored(ctx.root, dir):
        r.warn(dir & " is gitignored; installed skills will not be committed")
    let pkgDir = packageDir(ctx.root, pkg)
    if not dirExists(pkgDir):
      return err(userError("package " & pkg & " is not installed"))
    let scanned = scanSkills(pkgDir, pkg)
    if scanned.isErr:
      return err(scanned.error(userError("cannot scan skills")))
    var lock = readSkillLock(ctx.root)
    if lock.isErr:
      return err(lock.error(userError("cannot read skill lock")))
    var lk = lock.get(SkillLock())
    var count = 0
    for s in scanned.get(@[]):
      if lk.entries.hasKey(s.id) and
          lk.entries.getOrDefault(s.id, SkillLockEntry()).package != pkg and not ctx.opts.force:
        return err(conflictError("skill " & s.id & " is already provided by " &
                                 lk.entries.getOrDefault(s.id, SkillLockEntry()).package))
      var lastHash = ""
      var anyChanged = false
      for dir in dirs:
        let outcome = installSkill(ctx.root, dir, s.path, s.id,
                                   ctx.opts.force, ctx.opts.dryRun)
        if outcome.isErr:
          return err(outcome.error(conflictError("cannot install " & s.id)))
        lastHash = outcome.get(InstallOutcome()).hash
        if outcome.get(InstallOutcome()).changed:
          anyChanged = true
      if anyChanged:
        inc count
        let src = packageSource(ctx.root, pkg)
        var origin = pkg
        if src.commit.len > 0:
          origin.add "@" & src.commit[0 ..< min(7, src.commit.len)]
        if ctx.opts.dryRun:
          r.info("would install " & s.id & " from " & origin)
        else:
          r.info("installed " & s.id & " from " & origin)
      putSkillEntry(lk, ctx.root, pkg, s.id, lastHash)
    if not ctx.opts.dryRun:
      let written = writeSkillLock(ctx.root, lk)
      if written.isErr:
        return err(written.error(userError("cannot write skill lock")))
    return ok("{\"installed\":" & $count & "}")
  if sub == "remove":
    if ctx.opts.rest.len != 2:
      return err(usageError("usage: nimk skills remove <name>"))
    let id = ctx.opts.rest[1]
    var lock = readSkillLock(ctx.root)
    if lock.isErr:
      return err(lock.error(userError("cannot read skill lock")))
    var lk = lock.get(SkillLock())
    let expected = if lk.entries.hasKey(id): lk.entries.getOrDefault(id, SkillLockEntry()).hash else: ""
    var anyRemoved = false
    for dir in dirs:
      let removed = removeSkill(ctx.root, dir, id, expected, ctx.opts.force,
                                ctx.opts.dryRun)
      if removed.isErr:
        return err(removed.error(conflictError("cannot remove " & id)))
      if removed.get(false):
        anyRemoved = true
    lk.entries.del id
    if not ctx.opts.dryRun:
      discard writeSkillLock(ctx.root, lk)
    return ok("{\"removed\":" & jbool(anyRemoved) & "}")
  if sub == "verify":
    let lock = readSkillLock(ctx.root)
    if lock.isErr:
      return err(lock.error(userError("cannot read skill lock")))
    var all: seq[string] = @[]
    for dir in dirs:
      let problems = verifySkills(ctx.root, dir, lock.get(SkillLock()))
      if problems.isErr:
        return err(problems.error(verifyError("cannot verify skills")))
      for p in problems.get(@[]):
        all.add p
    for p in all:
      r.info(p)
    var data = "["
    for i in 0 ..< all.len:
      if i > 0: data.add ","
      data.add jstr(all[i])
    data.add "]"
    if all.len > 0:
      return err(verifyError("skills have " & $all.len & " issue(s)"))
    return ok(data)
  if sub == "update":
    let lock = readSkillLock(ctx.root)
    if lock.isErr:
      return err(lock.error(userError("cannot read skill lock")))
    var lk = lock.get(SkillLock())
    var ids: seq[string] = @[]
    for id in lk.entries.keys:
      ids.add id
    ids.sort()
    var updated = 0
    for id in ids:
      let e = lk.entries.getOrDefault(id, SkillLockEntry())
      let pkgDir = packageDir(ctx.root, e.package)
      if not dirExists(pkgDir):
        r.warn("package " & e.package & " is not installed; skipping " & id)
        continue
      let scanned = scanSkills(pkgDir, e.package)
      if scanned.isErr:
        r.warn("cannot scan " & e.package)
        continue
      var found = false
      for s in scanned.get(@[]):
        if s.id == id:
          found = true
          var skillForce = ctx.opts.force
          for dir in dirs:
            if lockHashMatches(ctx.root, dir, s.id, e):
              skillForce = true
          var lastHash = ""
          var anyChanged = false
          for dir in dirs:
            let outcome = installSkill(ctx.root, dir, s.path, s.id,
                                       skillForce, ctx.opts.dryRun)
            if outcome.isErr:
              return err(outcome.error(conflictError("cannot update " & id)))
            lastHash = outcome.get(InstallOutcome()).hash
            if outcome.get(InstallOutcome()).changed:
              anyChanged = true
          if anyChanged:
            inc updated
          putSkillEntry(lk, ctx.root, e.package, id, lastHash)
      if not found:
        r.warn("skill " & id & " is no longer in " & e.package)
    if not ctx.opts.dryRun:
      discard writeSkillLock(ctx.root, lk)
    return ok("{\"updated\":" & $updated & "}")
  return err(usageError("unknown skills command " & sub))

proc cmdDoctor(ctx: Context; r: var Reporter): Result[string, NimkError] =
  let lines = doctorLines(ctx.root, ctx.cfg, ctx.tc)
  for line in lines:
    r.info(line)
  var data = "["
  for i in 0 ..< lines.len:
    if i > 0: data.add ","
    data.add jstr(lines[i])
  data.add "]"
  result = ok(data)

proc cmdConfig(ctx: Context; r: var Reporter): Result[string, NimkError] =
  let text = renderConfig(ctx.cfg, ctx.root)
  for line in text.splitLines():
    if line.len > 0:
      r.info(line)
  return ok("{\"root\":" & jstr(ctx.root) & "}")

proc cmdInit(ctx: Context; r: var Reporter): Result[string, NimkError] =
  if ctx.opts.dryRun:
    r.info("would initialize " & ctx.root)
    return ok("{\"dryRun\":true}")
  var name = $lastPathPart(path(ctx.root))
  if name.len == 0:
    name = "app"
  var createdManifest = false
  if not hasManifest(ctx.root):
    var m = Manifest(name: name, version: "0.1.0", author: "nim-nation",
                     description: name, license: "MIT", srcDir: "src",
                     compiler: defaultCompiler, isNimk: true)
    m.requires.add parseRequirement("nim >= 0.6.5")
    let p = ctx.root / (name & ".nimk")
    let written = writeNimk(p, m)
    if written.isErr:
      return err(written.error(userError("cannot write " & p)))
    createdManifest = true
  r.info("initialized " & ctx.root)
  r.info("nimk renders " & name & ".nimble for pnak; `nimk nimble` writes it to disk")
  r.info("add `deps/` to .gitignore if it is not there yet")
  return ok("{\"manifest\":" & jbool(createdManifest) & "}")

proc cmdNimble(ctx: Context; r: var Reporter): Result[string, NimkError] =
  let mpath = findManifest(ctx.root)
  if mpath.isErr:
    return err(mpath.error(userError("cannot render .nimble")))
  if not mpath.get("").endsWith(".nimk"):
    r.info(mpath.get("") & " is already a .nimble manifest; nothing to render")
    return ok("{\"rendered\":false}")
  let rendered = renderNimble(mpath.get(""))
  if rendered.isErr:
    return err(rendered.error(userError("cannot render .nimble")))
  let target = nimblePathFor(mpath.get(""))
  if ctx.opts.dryRun:
    r.info("would write " & target)
    return ok("{\"rendered\":false,\"dryRun\":true}")
  var current = ""
  try:
    if fileExists(target):
      current = readFile(target)
  except:
    discard
  if current == rendered.get(""):
    r.info(target & " is up to date")
    return ok("{\"rendered\":false,\"current\":true}")
  let written = writeNimble(mpath.get(""))
  if written.isErr:
    return err(written.error(userError("cannot write " & target)))
  r.info("wrote " & target)
  r.info(target & " is generated: do not commit edits to it")
  return ok("{\"rendered\":true,\"file\":" & jstr(target) & "}")

proc commandManifest(ctx: Context): Result[Manifest, NimkError] =
  let mpath = findManifest(ctx.root)
  if mpath.isErr:
    return err(mpath.error(userError("cannot find manifest")))
  let loaded = loadManifest(mpath.get(""))
  if loaded.isErr:
    return err(loaded.error(userError("cannot read " & mpath.get(""))))
  ok[Manifest, NimkError](loaded.get(default(Manifest)))

proc compilerExecutable(ctx: Context): Result[string, NimkError] =
  ## Planning and dry-run only need a display path. Resolving nimony must not
  ## make `--dry-run` depend on a toolchain being installed.
  let tc = resolveNimony()
  if tc.isOk:
    return ok(tc.get(Toolchain()).nimony)
  let e = tc.error(toolError("nimony unavailable"))
  if ctx.opts.dryRun:
    return ok[string, NimkError]("nimony")
  return err(e)

proc hasSeparatedValueArg(args: seq[string]): bool =
  ## Nimony's options take their value with `:` or `=`. A separate value is
  ## argv for the program (after `--`) or a usage error, never a bin name.
  for arg in args:
    if arg in ["-p", "--path", "-d", "--define", "-o", "--out", "--outdir"]:
      return true
  false

proc compilerArgs(ctx: Context): seq[string] =
  result = ctx.opts.compilerArgs
  for a in ctx.opts.afterDash:
    result.add a

proc runCompilerArgs(ctx: Context): seq[string] =
  ## In `run`, everything after `--` belongs to the program only.
  ctx.opts.compilerArgs

proc programArgs(ctx: Context): seq[string] =
  ctx.opts.afterDash

proc planJson(plans: seq[BuildPlan]; backend: string; dryRun: bool): string =
  result = "{\"backend\":" & jstr(backend) & ",\"dryRun\":" & jbool(dryRun) &
           ",\"builds\":["
  for i in 0 ..< plans.len:
    if i > 0:
      result.add ","
    result.add "{\"bin\":" & jstr(plans[i].bin) &
               ",\"source\":" & jstr(plans[i].source) &
               ",\"output\":" & jstr(plans[i].output) & "}"
  result.add "]}"

proc runBuildPlans(ctx: Context; plans: seq[BuildPlan];
                   r: var Reporter): Result[bool, NimkError] =
  for plan in plans:
    let shown = displayCommand(plan.nimony, plan.args)
    if ctx.opts.dryRun:
      r.info("would run: " & shown)
    else:
      r.info("$ " & shown)
      let made = ensureOutputDir(plan)
      if made.isErr:
        return err(made.error(userError("cannot build " & plan.bin)))
      let run = runProcess(plan.nimony, plan.args, plan.workdir,
                           quiet = ctx.opts.quiet or ctx.opts.json)
      if run.code != 0:
        var detail = ""
        if run.output.len > 0:
          detail = ": " & run.output.strip
        return err(childError("nimony failed with exit " & $run.code & detail,
                              run.code))
      if not fileExists(plan.output):
        return err(childError("nimony exited successfully but did not produce " &
                              plan.output, 1))
  ok[bool, NimkError](true)

proc cmdBuild(ctx: Context; r: var Reporter): Result[string, NimkError] =
  let m = commandManifest(ctx)
  if m.isErr:
    return err(m.error(userError("cannot build")))
  let exe = compilerExecutable(ctx)
  if exe.isErr:
    return err(exe.error(toolError("cannot build")))
  if hasSeparatedValueArg(compilerArgs(ctx)):
    return err(usageError("compiler options need `:` or `=` (for example " &
                          "-p:src), not a separate value"))
  if ctx.opts.rest.len > 1:
    return err(usageError("usage: nimk build [bin] [--release] [--backend=NAME] [-- nimony options]"))
  let mm = m.get(default(Manifest))
  let requested = if ctx.opts.rest.len == 1: ctx.opts.rest[0] else: ""
  let plans = buildPlans(ctx.root, exe.get("nimony"), mm, requested,
                         ctx.opts.backend, ctx.opts.binDir, ctx.opts.release,
                         compilerArgs(ctx))
  if plans.isErr:
    return err(plans.error(userError("cannot build")))
  let list = plans.get(newSeq[BuildPlan]())
  let built = runBuildPlans(ctx, list, r)
  if built.isErr:
    return err(built.error(userError("build failed")))
  let effectiveBackend = if list.len > 0: list[0].backend
                       elif ctx.opts.backend.len > 0: ctx.opts.backend
                       else: mm.backend
  result = ok(planJson(list, effectiveBackend, ctx.opts.dryRun))

proc cmdRun(ctx: Context; r: var Reporter): Result[string, NimkError] =
  let m = commandManifest(ctx)
  if m.isErr:
    return err(m.error(userError("cannot run")))
  let exe = compilerExecutable(ctx)
  if exe.isErr:
    return err(exe.error(toolError("cannot run")))
  if hasSeparatedValueArg(runCompilerArgs(ctx)):
    return err(usageError("compiler options need `:` or `=` (for example " &
                          "-p:src), not a separate value"))
  if ctx.opts.rest.len > 1:
    return err(usageError("usage: nimk run [bin] [--release] [--backend=NAME] [-- args...]"))
  let mm = m.get(default(Manifest))
  let requested = if ctx.opts.rest.len == 1: ctx.opts.rest[0] else: ""
  let selected = runPlan(ctx.root, exe.get("nimony"), mm, requested,
                         ctx.opts.backend, ctx.opts.binDir, ctx.opts.release,
                         runCompilerArgs(ctx), programArgs(ctx))
  if selected.isErr:
    return err(selected.error(userError("cannot run")))
  let choice = selected.get((plan: BuildPlan(), args: newSeq[string]()))
  let built = runBuildPlans(ctx, @[choice.plan], r)
  if built.isErr:
    return err(built.error(userError("run failed")))
  let shown = displayCommand(choice.plan.output, choice.args)
  if ctx.opts.dryRun:
    r.info("would run: " & shown)
    return ok("{\"bin\":" & jstr(choice.plan.bin) &
              ",\"output\":" & jstr(choice.plan.output) &
              ",\"args\":" & jsonArgs(choice.args) & ",\"dryRun\":true}")
  r.info("$ " & shown)
  var run = RunResult()
  if ctx.opts.json:
    run = runProcess(choice.plan.output, choice.args, ctx.root, quiet = true)
  else:
    run = runProcessInherit(choice.plan.output, choice.args, ctx.root)
  if run.code != 0:
    var detail = ""
    if run.output.len > 0:
      detail = ": " & run.output.strip
    return err(childError("program exited with " & $run.code & detail, run.code))
  result = ok("{\"bin\":" & jstr(choice.plan.bin) &
              ",\"output\":" & jstr(choice.plan.output) &
              ",\"args\":" & jsonArgs(choice.args) &
              ",\"exitCode\":" & $run.code &
              ",\"stdout\":" & jstr(run.output) & "}")

proc taskByName(m: Manifest; name: string): Result[Task, NimkError] =
  for t in m.tasks:
    if t.name == name:
      return ok(t)
  var names: seq[string] = @[]
  for t in m.tasks:
    names.add t.name
  if names.len == 0:
    return err(userError("no tasks are declared in " & m.path))
  err[Task, NimkError](userError("task " & name & " is not declared in " &
                                       m.path & " (declared: " &
                                       names.join(", ") & ")"))

proc taskArgs(ctx: Context): seq[string] =
  result = @[]
  if ctx.opts.rest.len > 1:
    for i in 1 ..< ctx.opts.rest.len:
      result.add ctx.opts.rest[i]
  for a in ctx.opts.afterDash:
    result.add a

proc cmdTask(ctx: Context; r: var Reporter): Result[string, NimkError] =
  let m = commandManifest(ctx)
  if m.isErr:
    return err(m.error(userError("cannot run task")))
  let mm = m.get(default(Manifest))
  if ctx.opts.rest.len == 0 and ctx.opts.afterDash.len == 0:
    # No name: list the declared tasks, like nimble does.
    var data = "{\"tasks\":["
    for i in 0 ..< mm.tasks.len:
      let t = mm.tasks[i]
      if i > 0:
        data.add ","
      let kind = case t.kind
                 of taskCommand: "command"
                 of taskEcho: "echo"
                 of taskUnsupported: "unsupported"
      data.add "{\"name\":" & jstr(t.name) &
               ",\"description\":" & jstr(t.description) &
               ",\"kind\":" & jstr(kind) & "}"
      if not ctx.opts.json:
        r.info(t.name & "  " & t.description)
    data.add "]}"
    return ok(data)
  if ctx.opts.rest.len == 0:
    return err(usageError("usage: nimk task <name> [args...] (or `nimk task` to list)"))
  let name = ctx.opts.rest[0]
  let found = taskByName(mm, name)
  if found.isErr:
    return err(found.error(userError("cannot run task")))
  let t = found.get(Task())
  let args = taskArgs(ctx)
  case t.kind
  of taskUnsupported:
    return err(userError("task " & name & " at " & mm.path & ":" & $t.line &
                         " has an unsupported body; nimk only executes one " &
                         "literal `exec \"...\"` or `echo \"...\"` statement " &
                         "(NimScript bodies are not evaluated)"))
  of taskEcho:
    if ctx.opts.dryRun:
      r.info("would echo: " & t.body)
    else:
      # echo is task output, just like the child output of exec: show it
      # unless JSON owns stdout. `--quiet` must not hide it.
      if not ctx.opts.json:
        echo t.body
    return ok("{\"task\":" & jstr(name) & ",\"kind\":\"echo\"" &
              ",\"output\":" & jstr(t.body) & ",\"dryRun\":" &
              jbool(ctx.opts.dryRun) & "}")
  of taskCommand:
    var argv = parseCmdLine(t.body)
    if argv.len == 0:
      return err(userError("task " & name & " has an empty command"))
    let command = argv[0]
    var commandArgs: seq[string] = @[]
    for i in 1 ..< argv.len:
      commandArgs.add argv[i]
    for a in args:
      commandArgs.add a
    let shown = displayCommand(command, commandArgs)
    if ctx.opts.dryRun:
      r.info("would run: " & shown)
      return ok("{\"task\":" & jstr(name) & ",\"command\":" & jstr(command) &
                ",\"args\":" & jsonArgs(commandArgs) & ",\"dryRun\":true}")
    var run = RunResult()
    # A task's stdout is its result: --quiet hides nimk's own status, not
    # the command output (the same contract as `nimk run`).
    if ctx.opts.json:
      run = runProcess(command, commandArgs, ctx.root, quiet = true)
    else:
      run = runProcessInherit(command, commandArgs, ctx.root)
    if run.code != 0:
      var detail = ""
      if run.output.len > 0:
        detail = ": " & run.output.strip
      return err(childError("task " & name & " exited with " & $run.code & detail,
                            run.code))
    result = ok("{\"task\":" & jstr(name) & ",\"kind\":\"command\"" &
                ",\"command\":" & jstr(command) &
                ",\"args\":" & jsonArgs(commandArgs) &
                ",\"exitCode\":" & $run.code &
                ",\"stdout\":" & jstr(run.output) & "}")

proc cmdVersion(ctx: Context; r: var Reporter): Result[string, NimkError] =
  r.info("nimk " & NimkVersion)
  result = ok("{\"version\":" & jstr(NimkVersion) & "}")

proc helpText(): string =
  result = "nimk " & NimkVersion & " - pnak-first CLI for Nimony projects\n\n"
  result.add "usage: nimk <command> [options]\n\n"
  result.add "commands:\n"
  result.add "  init                         create <pkg>.nimk if missing\n"
  result.add "  nimble                       write the generated <pkg>.nimble\n"
  result.add "  add <git-url|path> [--link]  add a dependency and run pnak fetch\n"
  result.add "  remove <name>                remove a dependency\n"
  result.add "  install                      fetch dependencies (lock if present)\n"
  result.add "  lock [--check]               write/verify nimk.lock.nimble\n"
  result.add "  build [bin]                  compile the declared bin(s) with nimony\n"
  result.add "  run [bin] [-- args...]        build and run one bin (-- args go to it)\n"
  result.add "  task [name] [args...]         list or run a declared task (args append)\n"
  result.add "  skills list|install|remove|verify|update\n"
  result.add "  doctor                       toolchain and project diagnostics\n"
  result.add "  config                       show the effective configuration\n"
  result.add "  version                      print the version\n\n"
  result.add "options: --json --quiet --yes --no-skills --skills --force\n"
  result.add "         --dry-run --offline --deep --link --check --release\n"
  result.add "         --backend c|l|n|w|j --bin-dir DIR --jobs N --deps-dir DIR\n"
  result.add "global:    -h --help -V --version work with every command and never run\n"
  result.add "           a build.\n"
  result.add "\n"
  result.add "build:     nimony options go before or after `--`; nimk forces the -o:\n"
  result.add "           output. Option values must be attached (-p:src, not -p src).\n"
  result.add "run:       nimony options go before `--`; what follows it belongs to the\n"
  result.add "           program (nimk run [bin] [-d:release] [-- arg...]).\n"
  result.add "           Only the c, l and n backends produce executables.\n"
  result.add "task:      the body must be one `exec \"...\"` or `echo \"...\"`; NimScript\n"
  result.add "           bodies are rejected.\n"
  result.add "toolchain: build/run use nimony directly (no pnak); task needs neither\n"
  result.add "           nimony nor pnak, but reading a .nimk needs nifler. nimble and\n"
  result.add "           init need no toolchain.\n"

proc dispatch(ctx: Context; r: var Reporter): Result[string, NimkError] =
  case r.command
  of "init": cmdInit(ctx, r)
  of "add": cmdAdd(ctx, r)
  of "remove": cmdRemove(ctx, r)
  of "install": cmdInstall(ctx, r)
  of "lock": cmdLock(ctx, r)
  of "build": cmdBuild(ctx, r)
  of "run": cmdRun(ctx, r)
  of "task": cmdTask(ctx, r)
  of "skills": cmdSkills(ctx, r)
  of "doctor": cmdDoctor(ctx, r)
  of "config": cmdConfig(ctx, r)
  of "nimble": cmdNimble(ctx, r)
  of "version": cmdVersion(ctx, r)
  of "help", "":
    if not r.opts.json:
      echo helpText()
    ok("{\"help\":true}")
  else:
    err(usageError("unknown command " & r.command))

proc run*(args: seq[string]): int =
  randomize(getTime().toUnix)
  let parsed = parseArgs(args)
  if parsed.isErr:
    let e = parsed.error(usageError("bad arguments"))
    stderr.writeLine("nimk: " & $e)
    return e.exitCode
  let p = parsed.get(Parsed())
  # Help/version are global commands: `nimk build --help` must not build.
  if p.command == "help" or p.command.len == 0:
    echo helpText()
    return 0
  if p.command == "version":
    echo "nimk " & NimkVersion
    return 0
  var r = Reporter(opts: p.opts, command: p.command)
  var start = "."
  try:
    start = os.getCurrentDir()
  except:
    discard
  let root = findProjectRoot(start)
  let cfg = loadConfig(root)
  if cfg.isErr:
    let e = cfg.error(userError("bad configuration"))
    if p.opts.json:
      echo "{\"ok\":false,\"command\":" & jstr(p.command) & ",\"error\":" & jstr($e) & "}"
    else:
      stderr.writeLine("nimk: " & $e)
    return e.exitCode
  var ctx = Context(root: root, cfg: cfg.get(default(Config)), opts: p.opts,
                    tc: err(toolError("not resolved")))
  # Rendering the .nimble is pure text: it must work before any toolchain
  # exists (CI, fresh clones, machines with only pnak on PATH).
  if p.command != "help" and p.command != "version" and p.command != "init" and
      p.command != "nimble" and p.command != "config" and
      p.command != "skills" and p.command != "build" and
      p.command != "run" and p.command != "task":
    ctx.tc = resolveToolchain()
    if ctx.tc.isOk and p.command != "doctor":
      let v = checkPnakVersion(ctx.tc.get(Toolchain()))
      if v.isErr:
        ctx.tc = err(v.error(toolError("pnak version check failed")))
  var res = err[string, NimkError](userError("unexpected internal error"))
  try:
    res = dispatch(ctx, r)
  except:
    discard
  if res.isErr:
    let e = res.error(userError("command failed"))
    if p.opts.json:
      echo "{\"ok\":false,\"command\":" & jstr(p.command) & ",\"error\":" & jstr($e) &
           ",\"warnings\":" & warningsJson(r) & "}"
    else:
      stderr.writeLine("nimk: " & $e)
    return e.exitCode
  success(r, res.get("{}"))
  0