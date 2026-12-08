# Toolchain

`nimk` looks for `nimony`, `pnak` and `nifler` in this order:

1. `NIMK_TOOLCHAIN` (a directory containing the binaries).
2. `PATH`.

`pnak` resolves `nifler` relative to its own directory, so the two must sit
together; `nimk` fails with the expected path when `nifler` is missing.
`nimony` is optional for pnak-only commands and is reported by `doctor`.

`nimk build` and `nimk run` use `nimony` directly; `pnak` is not required for
either. They resolve `nimony`, plus `nifler` when the manifest is a `.nimk`
(pnak is never consulted). `nimk task` needs no compiler or pnak; it only needs
`nifler` when it has to read a `.nimk`. `nimk nimble` and `nimk init` need no
toolchain at all. The build backend is the first nimony argument: `c`
(default), `l`, `n`, `w` or `j`, and the output goes under `binDir` (`bin/` by
default). `c`, `l` and `n` are runnable; `j` appends `.js`, `w` appends
`.wasm`, and `nimk run` rejects both. nimk forces the final `-o:` and rejects
`-r`/`--run` (including valued forms) and user `-o:`/`--out:` overrides.
Library app types are rejected because they do not create the declared
executable. A zero compiler exit without the expected artifact is an error.

Versions come from `--version`; the minimum accepted pnak is `0.1.0`.
`nimk doctor` prints both paths and versions and is available as JSON.

There is no project config file. `<pkg>.nimk` is the package manifest:
nimk-specific keys (`name`, `compiler`) sit next to the nimble keys, and the
generated `<pkg>.nimble` only carries what pnak understands. `bin`, `binDir`,
`backend` and `task` are read from the same file. The token file is `0600` and
`NIMK_TOKEN` takes precedence when Nimkeep exists.