import std/[syncio, assertions, os, paths, dirs, tempfiles, strutils, monotimes, times]
import nimk/process

{.feature: "assumeSync".}

var checks = 0
proc check(cond: bool; what: string) =
  inc checks
  if not cond:
    raiseAssert("FAIL: " & what)

var tmp = ""
try:
  tmp = $createTempDir("nimk_proc_", "")
except:
  raiseAssert("temp dir")

# Enough output to fill the pipe buffer several times: this must not deadlock.
let big = tmp / "big.sh"
try:
  writeFile(big, "i=0\nwhile [ $i -lt 5000 ]; do echo \"line-$i-abcdefghij\"; i=$((i+1)); done\n")
except:
  raiseAssert("write big script")
let large = runProcess("sh", @[big], tmp, quiet = true)
check(large.code == 0, "large output exits zero")
check(large.output.contains("line-0-abcdefghij\n"), "large output starts")
check(large.output.contains("line-4999-abcdefghij\n"), "large output drains to the end")
check(large.output.len > 100_000, "large output is not truncated")

let both = runProcess("sh", @["-c", "printf 'out\\n'; printf 'err\\n' >&2; exit 7"],
                      tmp, quiet = true)
check(both.code == 7, "exit status is propagated")
check(both.output == "out\nerr\n", "stdout and stderr are captured")

let noNewline = runProcess("sh", @["-c", "printf out; printf err >&2"],
                           tmp, quiet = true)
check(noNewline.code == 0, "no-newline exits zero")
check(noNewline.output == "outerr", "no trailing newline is invented")

let quiet = runProcess("sh", @["-c", "printf 'visible\\n'"], tmp, quiet = true)
check(quiet.code == 0 and quiet.output == "visible\n", "quiet still captures")

let dry = runProcess("sh", @["-c", "exit 9"], tmp, dryRun = true)
check(dry.code == 0 and dry.output.len == 0, "dry run starts no process")

let backgroundStart = getMonoTime()
let background = runProcess("sh", @["-c", "sleep 2 & printf before"], tmp, quiet = true)
check(background.code == 0 and background.output == "before",
      "child output is captured before a background process exits")
check(getMonoTime() - backgroundStart < initDuration(seconds = 1),
      "inherited stdout does not delay the direct child result")

try:
  removeDir(path(tmp))
except:
  discard

echo "ok: " & $checks & " checks"