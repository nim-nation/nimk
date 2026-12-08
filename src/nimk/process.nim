## Child processes without a shell.
##
## startProcess takes an argv array. execProcess is deliberately not used:
## its default options include poEvalCommand, which runs "sh -c".

import std/[os, osproc, streams, syncio]
when not defined(windows):
  import std/posix/posix

type
  RunResult* = object
    code*: int
    output*: string

func displayCommand*(command: string; args: openArray[string]): string =
  result = quoteShell(command)
  for a in args:
    result.add ' '
    result.add quoteShell(a)

when not defined(windows):
  proc pipe(fds: ptr UncheckedArray[cint]): cint {.importc: "pipe", sideEffect.}
  proc fork(): Pid {.importc: "fork", sideEffect.}
  proc dup2(fd, newfd: cint): cint {.importc: "dup2", sideEffect.}
  proc chdir(path: cstring): cint {.importc: "chdir", sideEffect.}
  proc open(path: cstring; flags: cint): cint {.importc: "open", varargs, sideEffect.}
  proc execvp(file: pointer; argv: pointer): cint
    {.importc: "execvp", sideEffect.}

  proc bufferPtr(s: var string): pointer =
    cast[pointer](s.toCString)

  proc runProcessCaptured(command: string; args: openArray[string]; cwd: string): RunResult =
    result = RunResult(code: 0, output: "")
    var fds = [-1'i32, -1'i32]
    if pipe(fds[0].addr) != 0:
      return RunResult(code: 127, output: "cannot create process pipe\n")
    let flags = fcntl(fds[0], F_GETFL)
    if flags < 0 or fcntl(fds[0], F_SETFL, flags or O_NONBLOCK) < 0:
      discard close(fds[0])
      discard close(fds[1])
      return RunResult(code: 127, output: "cannot configure process pipe\n")
    var directory = cwd
    var values = newSeqOfCap[string](args.len + 1)
    values.add command
    for arg in args:
      values.add arg
    var argv = newSeqOfCap[pointer](args.len + 2)
    for i in 0 ..< values.len:
      argv.add cast[pointer](values[i].toCString)
    argv.add cast[pointer](0)
    let pid = fork()
    if pid < 0:
      discard close(fds[0])
      discard close(fds[1])
      return RunResult(code: 127, output: "cannot fork process\n")
    if pid == 0:
      let devnull = open("/dev/null", O_RDONLY)
      if devnull >= 0:
        discard dup2(devnull, 0)
        if devnull > 2:
          discard close(devnull)
      discard close(fds[0])
      discard dup2(fds[1], 1)
      discard dup2(fds[1], 2)
      if fds[1] > 2:
        discard close(fds[1])
      if directory.len > 0 and chdir(directory.toCString) != 0:
        posix.exitnow(127)
      discard execvp(values[0].toCString, cast[pointer](unsafeAddr argv[0]))
      posix.exitnow(127)
    discard close(fds[1])
    defer:
      discard close(fds[0])
    var buf = newString(65536)
    var status = 0'i32
    var exited = false
    var reaped = false
    while not exited:
      let count = posix.read(fds[0], bufferPtr(buf), buf.len)
      if count > 0:
        result.output.add buf[0 ..< count]
      elif count == 0:
        let waited = waitpid(pid, status, WNOHANG)
        if waited == pid:
          exited = true
          reaped = true
        elif waited < 0:
          exited = true
          reaped = true
        else:
          sleep(1)
      elif errno() != EAGAIN and errno() != EWOULDBLOCK and errno() != EINTR:
        exited = true
      else:
        let waited = waitpid(pid, status, WNOHANG)
        if waited == pid:
          exited = true
          reaped = true
          # Drain bytes written before the direct child exited, without waiting
          # for descendants that inherited the pipe.
          while true:
            let left = posix.read(fds[0], bufferPtr(buf), buf.len)
            if left <= 0:
              break
            result.output.add buf[0 ..< left]
        elif waited < 0:
          exited = true
          reaped = true
        else:
          sleep(1)
    if not reaped:
      discard waitpid(pid, status, 0)
    if WIFEXITED(status):
      result.code = WEXITSTATUS(status).int
    else:
      result.code = 128 + WTERMSIG(status).int

proc runProcess*(command: string; args: openArray[string]; cwd: string;
                 quiet = false; dryRun = false): RunResult =
  result = RunResult(code: 0, output: "")
  if dryRun:
    return
  when not defined(windows):
    result = runProcessCaptured(command, args, cwd)
    if not quiet and result.output.len > 0:
      stderr.write(result.output)
    return
  else:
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