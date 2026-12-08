## Child processes without a shell.
##
## startProcess takes an argv array. execProcess is deliberately not used:
## its default options include poEvalCommand, which runs "sh -c".

import std/[os, osproc, streams, syncio]

type
  RunResult* = object
    code*: int
    output*: string

func displayCommand*(command: string; args: openArray[string]): string =
  result = quoteShell(command)
  for a in args:
    result.add ' '
    result.add quoteShell(a)

proc runProcess*(command: string; args: openArray[string]; cwd: string;
                 quiet = false; dryRun = false): RunResult =
  result = RunResult(code: 0, output: "")
  if dryRun:
    return
  try:
    let p = startProcess(command, workingDir = cwd, args = args,
                         options = {poUsePath, poStdErrToStdOut})
    let s = p.outputStream
    # Drain bytes while the child runs. readLine would discard whether the
    # final line ended in a newline, which corrupts captured output such as
    # `printf out`. Poll only when a read has no data, then do a final drain
    # after exit so late output is not lost.
    var buf = newString(65536)
    var outp = ""
    while true:
      let count = readDataStr(s, buf, 0 ..< buf.len)
      if count > 0:
        outp.add buf[0 ..< count]
      else:
        let status = p.peekExitCode()
        if status != -1:
          break
        sleep(1)
    result.code = p.waitForExit()
    while true:
      let count = readDataStr(s, buf, 0 ..< buf.len)
      if count <= 0:
        break
      outp.add buf[0 ..< count]
    result.output = outp
    p.close()
    if not quiet and outp.len > 0:
      stderr.write(outp)
  except:
    result = RunResult(code: 127, output: "cannot execute " & command & "\n")

proc runProcessInherit*(command: string; args: openArray[string]; cwd: string;
                        dryRun = false): RunResult =
  ## Run with the parent's stdin/stdout/stderr. No pipes are created, so an
  ## interactive program keeps working. `quiet` and JSON callers use runProcess.
  result = RunResult(code: 0, output: "")
  if dryRun:
    return
  try:
    let p = startProcess(command, workingDir = cwd, args = args,
                         options = {poUsePath, poParentStreams})
    result.code = p.waitForExit()
    p.close()
  except:
    result = RunResult(code: 127, output: "cannot execute " & command & "\n")