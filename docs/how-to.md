# How to

Everything below assumes `pnak`, `nifler` and `nimony` from the Nimony
toolchain are on `PATH` (or `NIMK_TOOLCHAIN` points at their directory).
`nimk nimble`, `nimk init`, `nimk config`, `nimk skills` and tasks from a
`.nimble` work without it. Tasks from a `.nimk` still need `nifler` to parse
the manifest, but not `pnak` or `nimony`.

## Start a project

```sh
mkdir app && cd app
mkdir src
nimk init                 # writes app.nimk; nothing else
```

`app.nimk` is the manifest. Edit it directly:

```nim
version = "0.1.0"
author = "you"
description = "app"
license = "MIT"
srcDir = "src"
compiler = "nimony"

requires "nim >= 0.6.5"
```

The file name gives the package its name; `version`, `author`, `description`,
`license`, `srcDir` and every other nimble statement are read by nifler and
rendered for pnak. `compiler` is nimk-only and picks the toolchain (only
`nimony` exists in this release).

## Add a dependency

```sh
nimk add ../dep                      # local path
nimk add https://github.com/nim-nation/lattice#v0.1.0   # git URL + pin
nimk add --link ../dep               # link, no clone: deps/dep holds the path
```

`nimk add` appends one `requires` line to `app.nimk`, renders `app.nimble` for
that run, calls `pnak fetch` and offers the dependency's skills. If the fetch
fails, the manifest is restored byte for byte.

## Build and run

Declare the programs and where they go:

```nim
srcDir = "src"
bin = @["app"]
binDir = "bin"        # optional; bin/ is the default
backend = "c"         # optional; c (default), l, n, w or j
```

Then:

```sh
nimk install                     # pnak fetch from nimk.lock.nimble when present
nimk build                       # compile every declared bin
nimk build app --release         # only app, with -d:release
nimk run                         # build and run the single declared bin
nimk run app -- --flag value     # arguments after -- belong to the program
nimk run --json app -- --flag value
```

`nimk build` invokes `nimony <backend> <srcDir>/<bin>.nim -o:<binDir>/<bin>`
with an argv array, so it works without a shell. In `build`, compiler options
go to nimony whether they appear before or after `--`: `nimk build app
-d:danger` passes `-d:danger` to nimony. In `run`, what follows `--` is the
program's argv, not nimony's. Option values must be attached (`-p:src`, not
`-p src`). nimk appends the final `-o:<binDir>/<bin>` and rejects `-r`,
`--run` (including valued forms), `-o:` and `--out:` so compilation cannot run
the program or redirect the artifact. Library app types (`--app:lib` and
`--app:staticlib`) are rejected because they do not produce the promised
executable. A compiler that exits zero without creating the expected artifact
is still a build failure. `j` produces `.js` and `w` produces `.wasm` via
`nimk build`; `nimk run` accepts only `c`, `l` and `n`. `run` with several bins
and no name is an error; `build` with no name builds all of them.

A bare `pnak fetch` needs a `.nimble` to read, so in a `<pkg>.nimk`-only
project run `nimk install` (or render one first with `nimk nimble`).

## Tasks

`nimk task` lists the tasks in the manifest and runs one by name. It needs
neither pnak nor nimony; a `.nimk` manifest still needs `nifler` to be parsed:

```nim
task greet, "saluda", "echo hola"
task test, "pruebas":
  exec "nimony c -r tests/test_app.nim"
task shout, "grita":
  echo "a", "b"
```

```sh
nimk task                   # list names and descriptions
nimk task greet             # runs: echo hola
nimk task greet extra       # appends the extra argv
nimk task test -- --verbose # appends after the declared argv
```

Only a single literal `exec "..."` or `echo "..."` body is supported. The
command is split into argv (not run through a shell) and `echo` prints its
literals back to back, as Nim does. Bodies with several statements, `discard`,
control flow or expressions such as `exec "echo " & name` are reported as
unsupported rather than evaluated. Tasks never need `nimony` or `pnak`, and
`nimk run` never selects a task: `run` means a declared binary.

`build`, `run` and `task` accept `--dry-run`. It does not start the compiler,
binary or task command and does not write build outputs. Parsing a `.nimk`
still runs `nifler` and may create its temporary NIF file.

## Keep the generated .nimble

pnak still reads a `.nimble`, so nimk renders one per pnak call and removes it
afterwards (restoring whatever was there before). If an editor or an external
tool insists on a file:

```sh
nimk nimble              # writes <pkg>.nimble next to <pkg>.nimk
nimk nimble              # second run: "is up to date"
```

That file is generated. Do not edit it, and keep it out of git:

```gitignore
*.nimble
!nimk.lock.nimble
```

## Pin the whole closure

```sh
nimk lock                # pnak pin, read pnak.nif, write nimk.lock.nimble
nimk lock --check        # exit 4 when the lock is stale
```

`nimk.lock.nimble` carries `srcDir` and every direct and transitive dependency
pinned to a commit, so `nimk install` is reproducible. A pre-existing
`pnak.nif` is refused: in pnak 0.1.0 it wins over the manifest and drops
`srcDir` from `nimony.paths`.

## Skills

```sh
nimk skills list stratus
nimk skills install stratus
nimk skills verify
```

Skills are copied to `.agents/skills/<id>` and hashed in
`.agents/nimk.lock.json`. `NIMK_SKILLS_DIRS` (colon separated) adds extra
destinations for the rare setup that needs a shared or vendored directory.

## Check the project

```sh
nimk doctor
nimk doctor --json
nimk config
```

`doctor` reports the toolchain, the manifest (`compiler`, whether a rendered
`.nimble` is on disk and current), an unexpected `pnak.nif`, skill drift and
write permissions.

## In CI

Only `<pkg>.nimk` is committed, so a fresh clone has no manifest for
`pnak fetch` until one is rendered. Before a built `nimk` exists, render it in
shell (`ci/bootstrap-nimble.sh` in this repository does exactly that). With
`nimk` available, `nimk nimble` is enough: it needs no toolchain.

## Migrate an existing package

The supported flip is full `.nimk`-only:

1. Copy `<pkg>.nimble` to `<pkg>.nimk` and add `compiler = "nimony"` (a
   nimk-only key; it is stripped from the rendered `.nimble`). Keep `requires`
   and metadata identical.
2. Wrap the package's real checks as tasks (one literal command per task), for
   example `task check, "static checks", "sh ci/check.sh"` and
   `task test, "test suite", "sh run-tests.sh"`. `nimk task` runs one declared
   `exec`/`echo` body; keep complex logic in the shell scripts.
3. Copy `ci/bootstrap-nimble.sh` (the generic renderer) and make it executable.
4. Ignore the generated manifest and stop tracking it:
   `*.nimble` / `!nimk.lock.nimble` in `.gitignore`, then
   `git rm --cached <pkg>.nimble`.
5. In CI, render before `pnak fetch`: pass `pre-fetch-cmd: ci/bootstrap-nimble.sh`
   to `nim-nation/actions/fetch-deps@v1`, and in a clean-clone job run
   `sh ci/bootstrap-nimble.sh` before `pnak fetch`.
6. Verify: `sh ci/bootstrap-nimble.sh && nimk doctor && nimk task && sh ci/check.sh`.

Notes: do not add `bin =` for libraries; do not hand-edit `nimony.paths`; keep
dependency pins unchanged; the rendered `.nimble` is generated (never edit it).
`nimk convert` (`.nimble -> .nimk`) is planned to automate step 1.

This is the pattern applied across the nim-nation library packages (mass
adoption).