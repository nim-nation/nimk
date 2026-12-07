# How to

Everything below assumes `pnak`, `nifler` and `nimony` from the Nimony
toolchain are on `PATH` (or `NIMK_TOOLCHAIN` points at their directory). Only
`nimk nimble`, `nimk init`, `nimk config` and `nimk skills` work without it.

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

```sh
nimk install             # pnak fetch from nimk.lock.nimble when present
nimony c -r src/app.nim  # nimony.paths already points at src and deps/*/src
```

A bare `pnak fetch` needs a `.nimble` to read, so in a `<pkg>.nimk`-only
project run `nimk install` (or render one first with `nimk nimble`).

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