# nimk — agent notes

- `nimk` is pnak-first: it edits `<pkg>.nimk`, renders `<pkg>.nimble` for
  pnak, writes `nimk.lock.nimble` and calls `pnak`. It never runs
  `git clone/fetch/checkout`; only `rev-parse` and `remote get-url` to record
  commits.
- No shell. `process.nim` executes argv arrays; captured POSIX children use
  `fork`/`execvp` and inherited-stream children use `startProcess`, never
  `execCommand`/`execProcess` (its default includes `poEvalCommand`).
- Do not generate `pnak.nif`: pnak 0.1.0 drops `srcDir` when fetching from it.
  `nimk lock` uses `pnak pin` only as a resolver and deletes the NIF.
- Skills are untrusted data: reject symlinks, path traversal and special
  files; never execute anything from a skill.
- Tests: `./ci/check.sh` (check-only: compile + bootstrap contract) and
  `./run-tests.sh` (suite + fake-toolchain integration tests; builds
  `bin/nimk` first because the fake tests drive the real binary). CI runs
  them as separate jobs. Every test also builds as a static native binary on
  Linux x64 (`nimony n`), so a test cannot call `putEnv`/`setenv`; keep
  environment reads behind a pure function (see `skillsDirsFrom`).
- Only `nimk.nimk` is committed (`.gitignore` drops `*.nimble` except the
  lock). `ci/bootstrap-nimble.sh` renders `nimk.nimble` for CI and fresh
  clones; `ci/check.sh` fails if it disagrees with `nimk nimble`.
- There is no project `nimk.toml`. `<pkg>.nimk` is the manifest: Nim syntax
  parsed by nifler and read through lattice. Do not invent a second config
  format.
- `<pkg>.nimk` is the only file kept on disk. `nimk` renders `<pkg>.nimble`
  for each pnak call (`exposeNimble`/`cleanupNimble`: it removes the file or
  restores the previous one) and `nimk nimble` writes it permanently. Never
  hand the `.nimk` to pnak.
- `<pkg>.nimk` accepts every nimble statement and copies it verbatim. `name`
  and `compiler` are nimk-only and are stripped from the rendered `.nimble`;
  new package configuration goes there, not into a new file.
- `nimk nimble` and `nimk init` must run without a toolchain: rendering is
  text, not a pnak call. Keep them out of the toolchain resolution list.
- `--dry-run` writes no build output and starts no compiler, binary or task
  command (`exposeNimble` is skipped and `runProcess` returns early). Reading a
  `.nimk` still invokes `nifler` and may create a temporary NIF file. The fake
  pnak/nimony tests assert the command-level guarantees.
- `nimk build`/`nimk run` invoke `nimony` with an argv array, never a shell.
  They need `nimony`, not pnak. `nimk task` executes one declared
  `exec "..."`/`echo "..."` body with an argv array; arbitrary NimScript task
  bodies are rejected, not evaluated. `.nimble` tasks need no toolchain;
  `.nimk` tasks need `nifler` for parsing.
- `build` forces the final `-o:` output and rejects `-r`/`--run` (including
  valued forms), user `-o:`/`--out:` overrides and library app types. A zero
  compiler exit without the expected artifact is a failure. `run` rejects
  non-executable backends (`j`, `w`).
  `j` produces `.js`, `w` produces `.wasm`; only `c`, `l`, and `n` are runnable.
