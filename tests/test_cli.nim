import std/[syncio, assertions, result]
import nimk/cli

{.feature: "assumeSync".}

var checks = 0
proc check(cond: bool; what: string) =
  inc checks
  if not cond:
    raiseAssert("FAIL: " & what)

var p = parseArgs(@["build", "app", "--release", "--backend", "n",
                    "--bin-dir", "out", "-d:danger", "--", "-d:extra"])
check(p.isOk, "parse build")
var o = p.get(Parsed()).opts
check(p.get(Parsed()).command == "build", "build command")
check(o.rest == @["app"], "build bin")
check(o.release, "release")
check(o.backend == "n", "backend")
check(o.binDir == "out", "bin dir")
check(o.compilerArgs == @["-d:danger"], "compiler args")
check(o.afterDash == @["-d:extra"], "after dash compiler args")

p = parseArgs(@["run", "--json", "app", "--", "a b", "-x"])
check(p.isOk, "parse run")
o = p.get(Parsed()).opts
check(o.json, "run global flag before bin")
check(o.rest == @["app"], "run bin")
check(o.afterDash == @["a b", "-x"], "run program args")

p = parseArgs(@["run", "--release", "app"])
check(p.get(Parsed()).opts.release, "run release before bin")
check(p.get(Parsed()).opts.rest == @["app"], "run release bin")

p = parseArgs(@["run", "app", "-d:release"])
o = p.get(Parsed()).opts
check(not o.release, "-d:release stays a compiler argument")
check(o.compilerArgs == @["-d:release"], "-d:release keeps its argument position")
check(o.rest == @["app"], "-d:release does not become the bin")

p = parseArgs(@["task", "greet", "-x", "a b"])
check(p.isOk, "parse task")
o = p.get(Parsed()).opts
check(o.rest == @["greet", "-x", "a b"], "task args")

p = parseArgs(@["task", "greet", "--", "-x"])
o = p.get(Parsed()).opts
check(o.rest == @["greet"], "task name before --")
check(o.afterDash == @["-x"], "task args after --")

p = parseArgs(@["task"])
check(p.get(Parsed()).command == "task", "task list command")
check(p.get(Parsed()).opts.rest.len == 0, "task list has no name")

p = parseArgs(@["install", "--dry-run", "--", "x"])
o = p.get(Parsed()).opts
check(o.dryRun, "dry run")
check(o.rest == @["x"], "legacy -- appends to rest")
check(o.afterDash.len == 0, "legacy -- does not keep afterDash")

p = parseArgs(@["build", "--bogus"])
check(p.isOk and p.get(Parsed()).opts.compilerArgs == @["--bogus"],
      "build forwards unknown compiler options")
p = parseArgs(@["install", "--bogus"])
check(p.isErr, "other commands reject unknown flags")

p = parseArgs(@["build", "--help"])
check(p.isOk and p.get(Parsed()).command == "help", "build --help is global")
p = parseArgs(@["run", "--version"])
check(p.isOk and p.get(Parsed()).command == "version", "run --version is global")

echo "ok: " & $checks & " checks"