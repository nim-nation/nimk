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
    var line = ""
    var outp = ""
    while p.running:
      let s = p.outputStream
      while s.readLine(line):
        outp.add line
        outp.add '\n'
      sleep(10)
    let s = p.outputStream
    while s.readLine(line):
      outp.add line
      outp.add '\n'
    result.code = p.waitForExit()
    result.output = outp
    p.close()
    if not quiet and outp.len > 0:
      stderr.write(outp)
  except:
    result = RunResult(code: 127, output: "cannot execute " & command & "\n")