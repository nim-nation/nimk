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
nimk nimble                       # keep the generated .nimble on disk
nimk lock [--check]               # write/verify nimk.lock.nimble
nimk skills list|install|remove|verify|update
nimk nimble                       # write the generated .nimble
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
task demo, "run it", "nimk install"
```

The nimk-only keys (`name`, `compiler`) are not copied into the generated
`.nimble`; every other top-level statement is copied verbatim, so a `.nimk`
that only uses nimble syntax stays a valid `.nimble`. That is the seam where
package configuration grows (the `compiler` switch is the first one).

pnak still needs a `.nimble` file, so nimk renders one for each pnak call and
removes it afterwards (restoring any file that was already there). `nimk
nimble` writes it permanently; treat it as generated and do not edit it.

Global flags: `--json --quiet --yes --no-skills --skills --force --dry-run
--offline --deep --jobs N --deps-dir DIR`.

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