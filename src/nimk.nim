import std/[syncio, cmdline]
import nimk/cli

when isMainModule:
  quit(run(commandLineParams()))
