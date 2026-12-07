# Toolchain

`nimk` looks for `nimony`, `pnak` and `nifler` in this order:

1. `NIMK_TOOLCHAIN` (a directory containing the binaries).
2. `PATH`.

`pnak` resolves `nifler` relative to its own directory, so the two must sit
together; `nimk` fails with the expected path when `nifler` is missing.
`nimony` is optional for pnak-only commands and is reported by `doctor`.

Versions come from `--version`; the minimum accepted pnak is `0.1.0`.
`nimk doctor` prints both paths and versions and is available as JSON.

There is no project config file. `<pkg>.nimk` is the package manifest: nimk-specific keys (`name`, `compiler`) sit next to the nimble keys, and the generated `<pkg>.nimble` only carries what pnak understands. The token file is `0600` and `NIMK_TOKEN` takes precedence when Nimkeep exists.