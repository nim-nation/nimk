# nimk

`nimk`, the pnak-first CLI for Nimony projects. This is the local checkout of
`nim-nation/nimk` until the `nimkeep` org exists.

`nimk` never clones or installs dependencies itself. It edits `<pkg>.nimk`
(Nim syntax, parsed by nifler and read through lattice), renders the
`<pkg>.nimble` that pnak consumes, writes the lock, copies skills and calls
`pnak` for resolution and fetching.

## Build

```sh
sh ci/bootstrap-nimble.sh   # only nimk.nimk is committed; pnak reads a .nimble
pnak fetch
nimony c -d:release -o:bin/nimk src/nimk.nim
```

Afterwards `nimk nimble` keeps the rendered `nimk.nimble` in place; the file is
generated and gitignored.

`pnak fetch` needs `nifler` next to `pnak`; both come from the Nimony
toolchain (`hastur build all`). The only dependency is `lattice` v0.1.0.

## Commands

```sh
nimk init                         # <pkg>.nimk only
nimk add <git-url|path>           # edit <pkg>.nimk, render .nimble, fetch
nimk add --link <path>            # local link file in deps/
nimk remove <name>                # edit <pkg>.nimk, render, re-fetch
nimk install                      # fetch from nimk.lock.nimble when present
nimk build [bin]                  # compile the declared bin(s) with nimony
nimk run [bin] [-- args...]       # build and run one bin
nimk task [name] [args...]        # list or run a declared task
nimk nimble                       # keep the generated .nimble on disk
nimk lock [--check]               # write/verify nimk.lock.nimble
nimk skills list|install|remove|verify|update
nimk doctor
nimk config
```

## `<pkg>.nimk`

The manifest is Nim syntax. nifler parses it, nimk reads it through
`lattice` and `pnak` never sees it: nimk renders a `.nimble` next to it.

```nim
name = "nimk"                    # nimk-only: defaults to the file name
version = "0.1.0"
author = "nim-nation"
description = "nimk - pnak-first CLI for Nimony projects"
license = "MIT"
srcDir = "src"
compiler = "nimony"              # nimk-only: toolchain selector

requires "nim >= 0.6.5"
requires "https://github.com/nim-nation/lattice"

bin = @["nimk"]                  # anything .nimble understands passes through
binDir = "bin"                   # optional; defaults to bin/
backend = "c"                    # optional; c, l, n, w or j
task demo, "run it", "nimk install"
```

The nimk-only keys (`name`, `compiler`) are not copied into the generated
`.nimble`; every other top-level statement is copied verbatim, so a `.nimk`
that only uses nimble syntax stays a valid `.nimble`. That is the seam where
package configuration grows (the `compiler` switch is the first one).

pnak still needs a `.nimble` file, so nimk renders one for each pnak call and
removes it afterwards (restoring any file that was already there). `nimk
nimble` writes it permanently; treat it as generated and do not edit it.

`nimk build` compiles each `bin` with `nimony <backend> <src> -o:<binDir>/<bin>`
(default backend `c`, default output `bin/`). `nimk run` compiles one bin and
executes it; use `nimk run app -- --flag value` so the program receives its own
flags. Both accept `--release`, `--backend` and `--bin-dir`; in `build`,
arguments go to nimony whether they appear before or after `--`, while in `run`
they go to the program after `--`.

`nimk task` lists the declared tasks and runs one declared `exec`/`echo` body.
Tasks in a `.nimble` need no toolchain; a `.nimk` manifest needs `nifler` for
parsing, but not `nimony` or `pnak`. A task body with arbitrary NimScript is
rejected instead of being evaluated. `nimk run` never runs tasks: use `nimk task
<name>`.

Global flags: `--json --quiet --yes --no-skills --skills --force --dry-run
--offline --deep --jobs N --deps-dir DIR`. `build` and `run` also accept
`--release`, `--backend NAME` and `--bin-dir DIR`. `--dry-run` prints the
planned commands without writing binaries or starting the compiler, binary or
task command, for `build`/`run`/`task`. Reading a `.nimk` still invokes `nifler`
and may create a temporary NIF file. `task --quiet` silences nimk's status line
but never the command output; `task --json` owns stdout and captures the task
output. `build` rejects `-r`/`--run` (including valued forms) and `-o:`/`--out:`
compiler arguments: nimk owns the output path (use `binDir`). Library app types
(`--app:lib`, `--app:staticlib`) are rejected because they do not produce the
promised executable. `j` produces `.js` and `w` produces `.wasm`; only `c`, `l`,
and `n` are executable through `nimk run`.

`nimk install` refuses a pre-existing `pnak.nif`: pnak gives it precedence over
the manifest and, in pnak 0.1.0, drops the project's `srcDir` from
`nimony.paths`. See [docs/lock.md](docs/lock.md).

## Development

```sh
./ci/check.sh     # nimony check + tests
```

Docs: [how-to](docs/how-to.md), [pnak-first](docs/pnak-first.md),
[lock](docs/lock.md), [skills](docs/skills.md),
[toolchain](docs/toolchain.md). An example project lives in
[examples/hello](examples/hello).

## Status / next steps

- Mass adoption across the nim-nation packages is done (full `.nimk`-only
  flip per package: `<pkg>.nimk` is the source, `<pkg>.nimble` is rendered for
  `pnak` and gitignored, CI bootstraps it with `ci/bootstrap-nimble.sh`). The
  mechanical manifest conversion is still manual; a `nimk convert` command
  (`.nimble -> .nimk`) is the next step to make migration safe and repeatable.
- `nimk lock` / `nimk.lock.nimble` mass adoption across packages is still
  open (pnak resolves from the manifest today; the lock flow is documented in
  [docs/lock.md](docs/lock.md)).
- Install: build `bin/nimk` (`nimony c -d:release -o:bin/nimk src/nimk.nim`)
  and put it on `PATH` (for a local checkout a symlink works:
  `ln -sf "$(pwd)/bin/nimk" ~/.local/bin/nimk`). Verify with `nimk doctor`.