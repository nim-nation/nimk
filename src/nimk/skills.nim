## Skill discovery, installation and lock.
##
## A package ships skills/<id>/SKILL.md. nimk copies the whole directory to
## <project>/<skillsDir>/<id>, hashes the tree and records the source in
## .agents/nimk.lock.json. It never executes anything from a skill.

import std/[os, paths, dirs, files, result, strutils, syncio, algorithm, tables]
import std/[random, times]
import std/json
import std/crypto/sha2
import ./[errors, process]

type
  SkillMeta* = object
    name*: string
    description*: string

  SkillInfo* = object
    id*: string
    packageName*: string
    path*: string
    meta*: SkillMeta

  LockSource* = object
    kind*: string        ## "git" or "link"
    url*: string
    commit*: string
    path*: string
    portable*: bool

  SkillLockEntry* = object
    package*: string
    source*: LockSource
    path*: string
    hash*: string
    installedAt*: string

  SkillLock* = object
    entries*: Table[string, SkillLockEntry]

  TreeHash* = object
    hash*: string
    files*: int
    bytes*: int64

  InstallOutcome* = object
    changed*: bool
    hash*: string

  TreeEntry = object
    rel: string
    abs: string
    size: int64

const
  MaxSkillFiles* = 2000
  MaxSkillBytes*: int64 = 10'i64 * 1024 * 1024
  SkillLockFileName* = "nimk.lock.json"

func validSkillId*(s: string): bool =
  if s.len == 0 or s.len > 64:
    return false
  for i in 0 ..< s.len:
    let c = s[i]
    if c >= 'a' and c <= 'z':
      discard
    elif c >= '0' and c <= '9':
      discard
    elif c == '-':
      if i == 0 or i == s.len - 1 or s[i - 1] == '-':
        return false
    else:
      return false
  true

func safeRelative*(s: string): bool =
  if s.len == 0 or s.startsWith("/") or s.startsWith("~"):
    return false
  if s.contains("\\") or s.contains("\0"):
    return false
  for c in s:
    if ord(c) < 32:
      return false
  let parts = s.split('/')
  for p in parts:
    if p.len == 0 or p == "." or p == "..":
      return false
  true

func objSafe*(s: string): bool =
  if s.len == 0 or s.contains("/") or s.contains("\\") or s.contains("\0"):
    return false
  s != "." and s != ".."

proc stripQuotes(s: string): string =
  if s.len >= 2 and ((s[0] == '"' and s[s.len - 1] == '"') or
                     (s[0] == '\'' and s[s.len - 1] == '\'')):
    s[1 ..< s.len - 1]
  else:
    s

proc readTextFile(p: string): Result[string, NimkError] =
  try:
    result = ok(readFile(p))
  except:
    result = err(userError("cannot read " & p))

proc readSkillMeta*(p: string): Result[SkillMeta, NimkError] =
  let text = readTextFile(p)
  if text.isErr:
    return err(text.error(userError("cannot read " & p)))
  let lines = text.get("").splitLines()
  var started = false
  var closed = false
  var meta = SkillMeta()
  var current = ""
  for i in 0 ..< lines.len:
    let raw = lines[i]
    let t = raw.strip
    if not started:
      if t.len == 0:
        continue
      if t == "---":
        started = true
        continue
      return err(userError(p & ": SKILL.md must start with a --- frontmatter block"))
    if t == "---":
      closed = true
      break
    if raw.len > 0 and (raw[0] == ' ' or raw[0] == '\t'):
      if current == "description":
        let v = t
        if v.len > 0:
          if meta.description.len > 0:
            meta.description.add ' '
          meta.description.add v
      continue
    let colon = t.find(':')
    if colon < 0:
      continue
    let key = t[0 ..< colon].strip
    var value = t[colon + 1 .. t.len - 1].strip
    current = key
    if key == "name" or key == "description":
      if value == ">" or value == "|":
        value = ""
      value = stripQuotes(value)
      if key == "name":
        meta.name = value
      else:
        meta.description = value
  if not started or not closed:
    return err(userError(p & ": unterminated frontmatter"))
  if meta.description.len == 0:
    return err(userError(p & ": frontmatter needs a description"))
  result = ok(meta)

proc readLinkTarget(linkFile: string): string =
  try:
    for raw in lines(linkFile):
      let line = raw.strip
      if line.len > 0:
        if isAbsolute(path(line)):
          return line
        return $parentDir(path(linkFile)) / line
  except:
    discard
  ""

proc scanSkills*(pkgDir, pkgName: string): Result[seq[SkillInfo], NimkError] =
  let skillsDir = pkgDir / "skills"
  if not dirExists(skillsDir):
    return ok[seq[SkillInfo], NimkError](@[])
  if symlinkExists(skillsDir):
    return err(userError(skillsDir & " is a symlink"))
  var found: seq[SkillInfo] = @[]
  try:
    for kind, p in walkDir(path(skillsDir), relative = true):
      let id = $p
      if kind != pcDir:
        continue
      if not validSkillId(id):
        return err(userError("invalid skill id " & id.escape & " in " & pkgDir))
      let skillDir = skillsDir / id
      if symlinkExists(skillDir):
        return err(userError("skill " & id & " is a symlink"))
      let skillMd = skillDir / "SKILL.md"
      if not fileExists(skillMd):
        return err(userError("skill " & id & " has no SKILL.md"))
      if symlinkExists(skillMd):
        return err(userError(skillMd & " is a symlink"))
      let meta = readSkillMeta(skillMd)
      if meta.isErr:
        return err(meta.error(userError("bad skill " & id)))
      found.add SkillInfo(id: id, packageName: pkgName, path: skillDir,
                          meta: meta.get(SkillMeta()))
  except:
    return err(userError("cannot scan " & skillsDir))
  found.sort(proc (a, b: SkillInfo): int = cmp(a.id, b.id))
  result = ok(found)

proc collectTree(dir, base: string; entries: var seq[TreeEntry];
                 files, bytes: var int64): Result[bool, NimkError] =
  try:
    for kind, p in walkDir(path(dir), skipSpecial = true):
      let full = $p
      let relPath = relativePath(path(full), path(base))
      let rel = ($relPath).replace(DirSep, '/')
      if rel == ".git" or rel == ".DS_Store" or rel.startsWith(".git/"):
        continue
      if kind == pcLinkToFile or kind == pcLinkToDir or symlinkExists(full):
        return err(userError("refusing symlink " & rel))
      if kind == pcDir:
        let sub = collectTree(full, base, entries, files, bytes)
        if sub.isErr:
          return err(sub.error(userError("cannot walk " & full)))
      elif kind == pcFile:
        inc files
        if files > int64(MaxSkillFiles):
          return err(userError("skill has more than " & $MaxSkillFiles & " files"))
        var size = 0'i64
        try:
          size = getFileSize(full)
        except:
          return err(userError("cannot stat " & full))
        bytes += size
        if bytes > MaxSkillBytes:
          return err(userError("skill is larger than 10 MiB"))
        entries.add TreeEntry(rel: rel, abs: full, size: size)
      else:
        return err(userError("refusing special file " & rel))
    result = ok(true)
  except:
    result = err(userError("cannot walk " & dir))

proc hashTree*(dir: string): Result[TreeHash, NimkError] =
  var entries: seq[TreeEntry] = @[]
  var files = 0'i64
  var bytes = 0'i64
  let okTree = collectTree(dir, dir, entries, files, bytes)
  if okTree.isErr:
    return err(okTree.error(userError("cannot hash " & dir)))
  entries.sort(proc (a, b: TreeEntry): int = cmp(a.rel, b.rel))
  var h = initSha256()
  for e in entries:
    h.update(e.rel)
    h.update("\0")
    h.update($e.size)
    h.update("\0")
    let content = readTextFile(e.abs)
    if content.isErr:
      return err(userError("cannot read " & e.abs))
    h.update(content.get(""))
  let digest = h.finish()
  result = ok(TreeHash(hash: "sha256:" & toHex(digest), files: int(files),
                       bytes: bytes))

proc copyTree(src, dst: string; files, bytes: var int64): Result[bool, NimkError] =
  try:
    createDir(path(dst))
    for kind, p in walkDir(path(src), skipSpecial = true):
      let full = $p
      let relPath = relativePath(path(full), path(src))
      let rel = ($relPath).replace(DirSep, '/')
      if rel == ".git" or rel == ".DS_Store" or rel.startsWith(".git/"):
        continue
      let target = dst / rel
      if kind == pcLinkToFile or kind == pcLinkToDir or symlinkExists(full):
        return err(userError("refusing symlink " & rel))
      if kind == pcDir:
        let sub = copyTree(full, target, files, bytes)
        if sub.isErr:
          return err(sub.error(userError("cannot copy " & full)))
      elif kind == pcFile:
        inc files
        if files > int64(MaxSkillFiles):
          return err(userError("skill has more than " & $MaxSkillFiles & " files"))
        var size = 0'i64
        try:
          size = getFileSize(full)
        except:
          return err(userError("cannot stat " & full))
        bytes += size
        if bytes > MaxSkillBytes:
          return err(userError("skill is larger than 10 MiB"))
        copyFile(path(full), path(target))
      else:
        return err(userError("refusing special file " & rel))
    result = ok(true)
  except:
    result = err(userError("cannot copy " & src & " to " & dst))

proc skillLockPath*(root: string): string =
  root / ".agents" / SkillLockFileName

proc nullJson(): JsonNode =
  var t = createJsonTree()
  t.root

proc member(n: JsonNode; key: string): JsonNode =
  if kind(n) == JObject:
    for k, v in pairs(n):
      if k == key:
        return v
  nullJson()

proc readSkillLock*(root: string): Result[SkillLock, NimkError] =
  var lock = SkillLock(entries: initTable[string, SkillLockEntry]())
  let p = skillLockPath(root)
  if not fileExists(p):
    return ok(lock)
  let text = readTextFile(p)
  if text.isErr:
    return err(text.error(userError("cannot read " & p)))
  var doc = parseJson(text.get(""))
  if doc.hasError:
    return err(userError(p & ": " & doc.errorMsg))
  let skills = doc{"skills"}
  if kind(skills) == JObject:
    for id, node in pairs(skills):
      let src = member(node, "source")
      var e = SkillLockEntry()
      e.package = member(node, "package").getStr("")
      e.source.kind = member(src, "kind").getStr("git")
      e.source.url = member(src, "url").getStr("")
      e.source.commit = member(src, "commit").getStr("")
      e.source.path = member(src, "path").getStr("")
      e.source.portable = member(node, "portable").getBool(true)
      e.path = member(node, "path").getStr("")
      e.hash = member(node, "hash").getStr("")
      e.installedAt = member(node, "installedAt").getStr("")
      lock.entries[id] = e
  result = ok(lock)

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

func boolStr(b: bool): string =
  if b: "true" else: "false"

proc writeSkillLock*(root: string;
                     lock: SkillLock): Result[bool, NimkError] =
  var ids: seq[string] = @[]
  for id in lock.entries.keys:
    ids.add id
  ids.sort()
  var text = "{\n  \"version\": 1,\n  \"skills\": {"
  for i in 0 ..< ids.len:
    let id = ids[i]
    let e = lock.entries.getOrDefault(id, SkillLockEntry())
    if i > 0: text.add ","
    text.add "\n    " & jsonEscape(id) & ": {\n"
    text.add "      \"package\": " & jsonEscape(e.package) & ",\n"
    text.add "      \"source\": { \"kind\": " & jsonEscape(e.source.kind)
    if e.source.url.len > 0:
      text.add ", \"url\": " & jsonEscape(e.source.url)
    if e.source.commit.len > 0:
      text.add ", \"commit\": " & jsonEscape(e.source.commit)
    if e.source.path.len > 0:
      text.add ", \"path\": " & jsonEscape(e.source.path)
    text.add " },\n"
    text.add "      \"path\": " & jsonEscape(e.path) & ",\n"
    text.add "      \"hash\": " & jsonEscape(e.hash) & ",\n"
    text.add "      \"installedAt\": " & jsonEscape(e.installedAt) & ",\n"
    text.add "      \"portable\": " & boolStr(e.source.portable) & "\n"
    text.add "    }"
  if ids.len > 0:
    text.add "\n  "
  text.add "}\n}\n"
  let p = skillLockPath(root)
  try:
    createDir(path(p.parentDir))
    let tmp = p & ".tmp"
    writeFile(tmp, text)
    moveFile(path(tmp), path(p))
    result = ok(true)
  except:
    result = err(userError("cannot write " & p))

proc installSkill*(root, skillsDir, src, id: string; force: bool;
                   dryRun: bool): Result[InstallOutcome, NimkError] =
  if not validSkillId(id):
    return err(userError("invalid skill id " & id.escape))
  if not safeRelative(skillsDir):
    return err(userError("unsafe skills directory " & skillsDir.escape))
  let destRoot = root / skillsDir
  let dest = destRoot / id
  if symlinkExists(destRoot):
    return err(userError(destRoot & " is a symlink"))
  if symlinkExists(dest):
    return err(userError(dest & " is a symlink"))
  if dryRun:
    let h = hashTree(src)
    if h.isErr:
      return err(h.error(userError("cannot hash " & src)))
    return ok(InstallOutcome(changed: true, hash: h.get(TreeHash()).hash))
  let h = hashTree(src)
  if h.isErr:
    return err(h.error(userError("cannot hash " & src)))
  let newHash = h.get(TreeHash()).hash
  if dirExists(dest):
    let old = hashTree(dest)
    if old.isOk and old.get(TreeHash()).hash == newHash:
      return ok(InstallOutcome(changed: false, hash: newHash))
    if not force:
      return err(conflictError("skill " & id & " already exists with different content; use --force"))
  let tmp = destRoot / (".nimk-tmp-" & id & "-" & $rand(1_000_000_000))
  try:
    createDir(path(destRoot))
    if dirExists(tmp):
      removeDir(path(tmp))
  except:
    return err(userError("cannot prepare " & destRoot))
  var files = 0'i64
  var bytes = 0'i64
  let copied = copyTree(src, tmp, files, bytes)
  if copied.isErr:
    try:
      removeDir(path(tmp))
    except:
      discard
    return err(copied.error(userError("cannot copy skill " & id)))
  try:
    if dirExists(dest):
      let backup = destRoot / (".nimk-old-" & id & "-" & $rand(1_000_000_000))
      moveDir(path(dest), path(backup))
      moveDir(path(tmp), path(dest))
      removeDir(path(backup))
    else:
      moveDir(path(tmp), path(dest))
    result = ok(InstallOutcome(changed: true, hash: newHash))
  except:
    result = err(userError("cannot install " & dest))

proc removeSkill*(root, skillsDir, id, expectedHash: string;
                  force: bool; dryRun = false): Result[bool, NimkError] =
  if not validSkillId(id):
    return err(userError("invalid skill id " & id.escape))
  if not safeRelative(skillsDir):
    return err(userError("unsafe skills directory " & skillsDir.escape))
  let dest = root / skillsDir / id
  if symlinkExists(dest):
    return err(userError(dest & " is a symlink"))
  if not dirExists(dest):
    return ok(false)
  if not force and expectedHash.len > 0:
    let h = hashTree(dest)
    if h.isOk and h.get(TreeHash()).hash != expectedHash:
      return err(conflictError("skill " & id & " has local changes; use --force"))
  if dryRun:
    return ok(true)
  try:
    removeDir(path(dest))
    result = ok(true)
  except:
    result = err(userError("cannot remove " & dest))

proc verifySkills*(root, skillsDir: string;
                   lock: SkillLock): Result[seq[string], NimkError] =
  var problems: seq[string] = @[]
  for id, e in lock.entries:
    let dest = root / skillsDir / id
    if symlinkExists(dest):
      problems.add id & ": is a symlink"
      continue
    if not dirExists(dest):
      problems.add id & ": missing at " & dest
      continue
    let h = hashTree(dest)
    if h.isErr:
      problems.add id & ": cannot hash"
    elif h.get(TreeHash()).hash != e.hash:
      problems.add id & ": hash changed"
  let destRoot = root / skillsDir
  if dirExists(destRoot):
    try:
      for kind, p in walkDir(path(destRoot), relative = true):
        if kind == pcDir and not lock.entries.hasKey($p):
          problems.add $p & ": installed but not in the lock"
    except:
      problems.add "cannot scan " & destRoot
  result = ok(problems)

proc isIgnored*(root, rel: string): bool =
  let r = runProcess("git", @["-C", root, "check-ignore", "-q", rel], root,
                     quiet = true)
  r.code == 0

proc packageDir*(root, pkg: string): string =
  let depsDir = root / "deps"
  let link = depsDir / pkg
  if fileExists(link) and not dirExists(link):
    let target = readLinkTarget(link)
    if target.len > 0:
      return target
  depsDir / pkg

proc packageSource*(root, pkg: string): LockSource =
  let depsDir = root / "deps"
  let link = depsDir / pkg
  if fileExists(link) and not dirExists(link):
    let target = readLinkTarget(link)
    var commit = ""
    if target.len > 0:
      let r = runProcess("git", @["-C", target, "rev-parse", "HEAD"], root,
                         quiet = true)
      if r.code == 0:
        commit = r.output.strip
    return LockSource(kind: "link", path: target, commit: commit,
                      portable: false)
  let pkgDir = depsDir / pkg
  var url = ""
  var commit = ""
  if dirExists(pkgDir):
    let r = runProcess("git", @["-C", pkgDir, "remote", "get-url", "origin"],
                       root, quiet = true)
    if r.code == 0:
      url = r.output.strip
    let c = runProcess("git", @["-C", pkgDir, "rev-parse", "HEAD"], root,
                       quiet = true)
    if c.code == 0:
      commit = c.output.strip
  LockSource(kind: "git", url: url, commit: commit, path: pkgDir,
             portable: url.len > 0)

proc nowIso*(): string =
  $now()