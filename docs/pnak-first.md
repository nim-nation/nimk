# pnak-first

`nimk` is a client, not a second package manager.

| Responsibility | nimk | pnak |
|---|---|---|
| Edit/read `<pkg>.nimk` | yes | no |
| Render `<pkg>.nimble` | yes (on demand, or `nimk nimble`) | reads |
| Resolve the closure | only through pnak | yes |
| Clone/update `deps/` | no | yes |
| Write `nimony.paths` | no | yes |
| Write the lock | `nimk.lock.nimble` | provides commits via `pin` |
| Copy skills | yes | no |

`nimk add` appends a `requires` line to `<pkg>.nimk`, then runs `pnak
fetch` on a `.nimble` rendered for that call (removed afterwards). `nimk
install` runs `pnak fetch` on `nimk.lock.nimble` when it exists, otherwise on
the rendered `.nimble`.
Because only `<pkg>.nimk` is committed, CI and a fresh clone have no manifest
for pnak until `ci/bootstrap-nimble.sh` renders it; the shared workflow runs
that script through `pre-fetch-cmd` before `pnak fetch`.

Rendering is pure text: `nimk nimble` needs no toolchain, no nifler and no
network, so it also works in a fresh clone. `--dry-run` never writes the
rendered file and never starts a process.

`nimk lock` runs `pnak pin` on the rendered `.nimble`, reads the generated
`pnak.nif`, writes `nimk.lock.nimble` and removes the NIF and the rendered
`.nimble`.

nimk reads commits with `git -C deps/<pkg> rev-parse HEAD` and remotes with
`git remote get-url origin`; it never runs git commands that modify a
repository.