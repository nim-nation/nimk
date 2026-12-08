## Build, run and task planning.
##
## nimk compiles with nimony directly; pnak remains the resolver/fetcher.
## argv is always built here so commands never need a shell.

import std/[os, paths, dirs, result, strutils]
import ./[errors, manifest]

const
  supportedBackends* = ["c", "l", "n", "w", "j"]
  runnableBackends* = ["c", "l", "n"]
  defaultBinDir* = "bin"

type
  BuildPlan* = object
    bin*: string
    source*: string
    output*: string
    backend*: string
    nimony*: string
    workdir*: string
    args*: seq[string]

proc pathUnder*(root, p: string): string =
  if isAbsolute(path(p)):
    p
  else:
    $(path(root) / path(p))

func binaryFile*(bin: string): string =
  if ExeExt.len == 0:
    bin
  else:
    bin.addFileExt(ExeExt)

func artifactFile*(bin, backend: string): string =
  ## The file nimony leaves behind. `j` and `w` append their own extension.
  case backend
  of "j": bin & ".js"
  of "w": bin & ".wasm"
  else: binaryFile(bin)

func validBinName(bin: string): bool =
  bin.len > 0 and bin != "." and bin != ".." and
    not bin.contains('/') and not bin.contains('\\') and
    not bin.contains('\0')

proc selectBackend*(requested, configured: string): Result[string, NimkError] =
  let chosen = if requested.len > 0: requested
               elif configured.len > 0: configured
               else: "c"
  if chosen notin supportedBackends:
    return err(usageError("unsupported backend " & chosen &
                          " (expected " & supportedBackends.join(", ") & ")"))
  result = ok(chosen)

proc planFor*(root, nimony, bin, srcDir, binDir, backend: string;
              release: bool; compilerArgs: seq[string]): BuildPlan =
  let src = if srcDir.len > 0: pathUnder(root, srcDir) else: root
  let outDir = if binDir.len > 0: pathUnder(root, binDir)
               else: pathUnder(root, defaultBinDir)
  result = BuildPlan(bin: bin,
                     source: $(path(src) / path(bin & ".nim")),
                     output: $(path(outDir) / path(artifactFile(bin, backend))),
                     backend: backend,
                     nimony: nimony,
                     workdir: root,
                     args: @[])
  result.args.add backend
  if release:
    result.args.add "-d:release"
  result.args.add result.source
  for arg in compilerArgs:
    result.args.add arg
  # The output is nimk's contract; a user -o cannot redirect it.
  result.args.add "-o:" & result.output

proc validateCompilerArgs*(args: seq[string]): Result[bool, NimkError] =
  for arg in args:
    if arg == "-r" or arg == "--run" or arg.startsWith("-r=") or
       arg.startsWith("-r:") or arg.startsWith("--run=") or
       arg.startsWith("--run:"):
      return err(usageError("nimony " & arg &
                            " would run the program during compilation; " &
                            "use `nimk run` instead"))
    if (arg.startsWith("--app=") or arg.startsWith("--app:")) and
       arg[6 .. ^1].toLowerAscii in ["lib", "staticlib"]:
      return err(usageError("nimony " & arg &
                            " does not produce an executable; build a library outside nimk"))
    if arg == "-o" or arg == "--out" or arg.startsWith("-o:") or
       arg.startsWith("-o=") or arg.startsWith("--out:") or
       arg.startsWith("--out="):
      return err(usageError("nimony " & arg &
                            " cannot replace nimk's output path; use `nimk build` " &
                            "and `binDir` instead"))
  ok[bool, NimkError](true)

proc buildPlans*(root, nimony: string; m: Manifest;
                 requested, backend, outDir: string; release: bool;
                 compilerArgs: seq[string]): Result[seq[BuildPlan], NimkError] =
  let validArgs = validateCompilerArgs(compilerArgs)
  if validArgs.isErr:
    return err(validArgs.error(usageError("bad compiler arguments")))
  let chosen = selectBackend(backend, m.backend)
  if chosen.isErr:
    return err(chosen.error(usageError("bad backend")))
  let effectiveBackend = chosen.get("c")
  let effectiveDir = if outDir.len > 0: outDir else: m.binDir
  if m.bins.len == 0:
    return err(userError("no bin is declared in " & m.path &
                         "; add bin = @[\"app\"]"))
  var bins: seq[string] = @[]
  if requested.len > 0:
    if requested notin m.bins:
      return err(userError("bin " & requested & " is not declared in " & m.path &
                           " (declared: " & m.bins.join(", ") & ")"))
    bins = @[requested]
  else:
    bins = m.bins
  var plans: seq[BuildPlan] = @[]
  for bin in bins:
    if not validBinName(bin):
      return err(userError("invalid bin name " & bin))
    plans.add planFor(root, nimony, bin, m.srcDir, effectiveDir,
                      effectiveBackend, release, compilerArgs)
  ok[seq[BuildPlan], NimkError](plans)

proc runPlan*(root, nimony: string; m: Manifest;
              requested, backend, outDir: string; release: bool;
              compilerArgs, programArgs: seq[string]):
              Result[tuple[plan: BuildPlan, args: seq[string]], NimkError] =
  if m.bins.len == 0:
    return err(userError("no bin is declared in " & m.path &
                         "; add bin = @[\"app\"]"))
  var selected = ""
  if requested.len > 0:
    if requested notin m.bins:
      return err(userError("bin " & requested & " is not declared in " & m.path &
                           " (declared: " & m.bins.join(", ") & ")"))
    selected = requested
  else:
    if m.bins.len > 1:
      return err(usageError("multiple bins declared (" & m.bins.join(", ") &
                            "); use: nimk run <bin> [-- args...]"))
    selected = m.bins[0]
  let plans = buildPlans(root, nimony, m, selected, backend, outDir, release,
                         compilerArgs)
  if plans.isErr:
    return err(plans.error(userError("cannot plan run")))
  let list = plans.get(newSeq[BuildPlan]())
  if list.len != 1:
    return err(userError("cannot select a single bin for " & selected))
  if list[0].backend notin runnableBackends:
    return err(usageError("backend " & list[0].backend &
                          " does not produce an executable; use `nimk build`"))
  ok[tuple[plan: BuildPlan, args: seq[string]], NimkError](
    (plan: list[0], args: programArgs))

proc ensureOutputDir*(plan: BuildPlan): Result[bool, NimkError] =
  try:
    createDir(parentDir(path(plan.output)))
    result = ok(true)
  except:
    result = err(userError("cannot create output directory for " & plan.output))