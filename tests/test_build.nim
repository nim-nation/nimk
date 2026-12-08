import std/[syncio, assertions, os, paths, dirs, tempfiles, strutils, result]
import nimk/[errors, manifest, build]

{.feature: "assumeSync".}

var checks = 0
proc check(cond: bool; what: string) =
  inc checks
  if not cond:
    raiseAssert("FAIL: " & what)

var m = Manifest(name: "app", srcDir: "src", binDir: "dist",
                 backend: "c", bins: @["app", "tool"])

var p = planFor("/tmp/proj", "/opt/nimony/nimony", "app", m.srcDir,
                "dist", "c", true, @["-d:danger"])
check(p.source == "/tmp/proj/src/app.nim", "source path")
check(p.output == "/tmp/proj/dist/app", "output path")
check(p.args[0] == "c", "backend first")
check(p.args[1] == "-d:release", "release flag")
check(p.args[2] == "/tmp/proj/src/app.nim", "source arg")
check(p.args[3] == "-d:danger", "compiler args preserved")
check(p.args[^1] == "-o:/tmp/proj/dist/app", "output forced")

p = planFor("/tmp/proj", "/opt/nimony/nimony", "app", "src", "", "j", false, @[])
check(p.output == "/tmp/proj/bin/app.js", "default bin dir")
check(p.args[0] == "j", "js backend")
check(p.args.len == 3, "backend/source/output args")

p = planFor("/tmp/proj", "/opt/nimony/nimony", "app", "src", "", "w", false, @[])
check(p.output == "/tmp/proj/bin/app.wasm", "wasm artifact extension")
check(artifactFile("app", "c") == "app", "native artifact name")
check(artifactFile("app", "j") == "app.js", "js artifact name")
check(artifactFile("app", "w") == "app.wasm", "wasm artifact name")
check(runnableBackends == @["c", "l", "n"], "runnable backends")

check(selectBackend("", "").get("") == "c", "default backend")
check(selectBackend("n", "c").get("") == "n", "requested wins")
check(selectBackend("w", "").get("") == "w", "w backend")
check(selectBackend("nope", "").isErr, "bad backend rejected")

var plans = buildPlans("/tmp/proj", "/opt/nimony/nimony", m, "", "", "",
                       false, @[])
check(plans.isOk, "all bins planned")
check(plans.get(newSeq[BuildPlan]()).len == 2, "both bins")
check(plans.get(newSeq[BuildPlan]())[1].output == "/tmp/proj/dist/tool", "second bin")

plans = buildPlans("/tmp/proj", "/opt/nimony/nimony", m, "tool", "", "",
                   false, @[])
check(plans.get(newSeq[BuildPlan]()).len == 1, "one requested bin")
check(plans.get(newSeq[BuildPlan]())[0].bin == "tool", "requested bin")

var missing = buildPlans("/tmp/proj", "/opt/nimony/nimony", m, "ghost", "", "",
                         false, @[])
check(missing.isErr, "missing bin rejected")

var empty = Manifest(name: "empty", srcDir: "src")
missing = buildPlans("/tmp/proj", "/opt/nimony/nimony", empty, "", "", "",
                     false, @[])
check(missing.isErr, "no bins rejected")

var unsafe = Manifest(name: "bad", srcDir: "src", bins: @["../escape"])
missing = buildPlans("/tmp/proj", "/opt/nimony/nimony", unsafe, "", "", "",
                     false, @[])
check(missing.isErr, "path traversal bin rejected")

let chosen = runPlan("/tmp/proj", "/opt/nimony/nimony", m, "app", "", "out",
                     false, @[], @["a", "b c"])
check(chosen.isOk, "run plan")
let choice = chosen.get((plan: BuildPlan(), args: newSeq[string]()))
check(choice.plan.bin == "app", "run selects first bin")
check(choice.args == @["a", "b c"], "run keeps argv")

let ambiguous = runPlan("/tmp/proj", "/opt/nimony/nimony", m, "", "", "",
                        false, @[], @[])
check(ambiguous.isErr, "run refuses ambiguous bins")
let oneBin = runPlan("/tmp/proj", "/opt/nimony/nimony",
                     Manifest(name: "x", srcDir: "src", bins: @["solo"]),
                     "", "", "", false, @[], @[])
check(oneBin.isOk and oneBin.get((plan: BuildPlan(),
                                  args: newSeq[string]())).plan.bin == "solo",
      "run single bin")

let jsRun = runPlan("/tmp/proj", "/opt/nimony/nimony", m, "app", "j", "", false,
                    @[], @[])
check(jsRun.isErr, "run rejects js backend")
let wasmRun = runPlan("/tmp/proj", "/opt/nimony/nimony", m, "app", "w", "", false,
                      @[], @[])
check(wasmRun.isErr, "run rejects wasm backend")
let runArgv = runPlan("/tmp/proj", "/opt/nimony/nimony", m, "app", "c", "", false,
                      @["-d:extra"], @["p q"])
check(runArgv.isOk, "run with compiler args")
let runArgvChoice = runArgv.get((plan: BuildPlan(), args: newSeq[string]()))
check(runArgvChoice.plan.args == @["c", "/tmp/proj/src/app.nim", "-d:extra",
                                  "-o:/tmp/proj/dist/app"], "run compiler args")
check(runArgvChoice.args == @["p q"], "run program args only")
check(validateCompilerArgs(@["-d:release"]).isOk, "compiler args accepted")
check(validateCompilerArgs(@["--run=true"]).isErr, "long run flag value rejected")
check(validateCompilerArgs(@["-r=true"]).isErr, "short run flag value rejected")
check(validateCompilerArgs(@["--app:lib"]).isErr, "library app output rejected")
check(validateCompilerArgs(@["--app=staticlib"]).isErr, "static library app output rejected")
check(validateCompilerArgs(@["--app:console"]).isOk, "console app accepted")
check(validateCompilerArgs(@["-r"]).isErr, "run flag rejected")
check(validateCompilerArgs(@["--run"]).isErr, "long run flag rejected")
check(validateCompilerArgs(@["-o:other"]).isErr, "output override rejected")
check(validateCompilerArgs(@["--out:other"]).isErr, "long output override rejected")
check(validateCompilerArgs(@["-o=other"]).isErr, "equals output override rejected")
check(validateCompilerArgs(@["--out=other"]).isErr, "long equals output override rejected")
check(validateCompilerArgs(@["-o"]).isErr, "split output override rejected")

var tmp = ""
try:
  tmp = $createTempDir("nimk_build_", "")
except:
  raiseAssert("temp dir")
let outPlan = BuildPlan(bin: "x", source: "/tmp/x.nim", output: tmp / "a" / "x",
                        backend: "c", nimony: "/bin/true", workdir: tmp, args: @[])
check(ensureOutputDir(outPlan).isOk, "output dir")
check(dirExists(tmp / "a"), "output dir created")
try:
  removeDir(path(tmp))
except:
  discard

echo "ok: " & $checks & " checks"