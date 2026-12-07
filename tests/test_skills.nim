import std/[syncio, assertions, os, paths, dirs, tempfiles]
import nimk/skills

{.feature: "assumeSync".}

var checks = 0
proc check(cond: bool; what: string) =
  inc checks
  if not cond:
    raiseAssert("FAIL: " & what)

check(validSkillId("nimony-http"), "kebab id")
check(validSkillId("solid-2.0") == false, "dot rejected")
check(validSkillId("-bad") == false, "leading dash")
check(validSkillId("Bad") == false, "uppercase")
check(safeRelative(".agents/skills"), "safe relative")
check(safeRelative("../escape") == false, "parent rejected")
check(safeRelative("/abs") == false, "absolute rejected")

var tmp = ""
try:
  tmp = $createTempDir("nimk_skills_", "")
except:
  raiseAssert("temp dir")
let src = tmp / "pkg" / "skills" / "demo"
try:
  createDir(path(src))
  writeFile(src / "SKILL.md", "---\nname: Demo\ndescription: A demo skill.\n---\n\n# Demo\n")
  writeFile(src / "notes.txt", "notes\n")
except:
  raiseAssert("fixture")

let meta = readSkillMeta(src / "SKILL.md")
check(meta.isOk, "read meta")
check(meta.get(SkillMeta()).description == "A demo skill.", "description")
check(meta.get(SkillMeta()).name == "Demo", "display name")

let h1 = hashTree(src)
check(h1.isOk, "hash")
try:
  writeFile(src / "notes.txt", "changed\n")
except:
  raiseAssert("write changed")
let h2 = hashTree(src)
check(h1.get(TreeHash()).hash != h2.get(TreeHash()).hash, "hash changes")

try:
  writeFile(src / "notes.txt", "notes\n")
except:
  raiseAssert("restore notes")
let inst = installSkill(tmp, ".agents/skills", src, "demo", true, false)
check(inst.isOk, "install")
check(inst.get(InstallOutcome()).changed, "install changed")
check(dirExists(tmp / ".agents" / "skills" / "demo"), "dest exists")

let lock = readSkillLock(tmp)
check(lock.isOk, "read lock")
var lk = lock.get(SkillLock())
lk.entries["demo"] = SkillLockEntry(package: "pkg", path: "skills/demo",
                                     hash: inst.get(InstallOutcome()).hash,
                                     installedAt: nowIso())
check(writeSkillLock(tmp, lk).isOk, "write lock")
let problems = verifySkills(tmp, ".agents/skills", readSkillLock(tmp).get(SkillLock()))
check(problems.isOk and problems.get(@[]).len == 0, "verify clean")

let removed = removeSkill(tmp, ".agents/skills", "demo", "", true, true)
check(removed.isOk and dirExists(tmp / ".agents" / "skills" / "demo"), "dry-run remove")
let removed2 = removeSkill(tmp, ".agents/skills", "demo", "", true, false)
check(removed2.isOk and not dirExists(tmp / ".agents" / "skills" / "demo"), "remove")
try:
  removeDir(path(tmp))
except:
  discard

echo "ok: " & $checks & " checks"