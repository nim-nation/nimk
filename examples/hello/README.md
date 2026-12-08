# hello

A minimal project with a `<pkg>.nimk` manifest. Nothing here is generated: the
only manifest in the tree is `hello.nimk`.

```sh
cd examples/hello
nimk install            # renders hello.nimble, runs pnak fetch
nimk build               # compiles bin/hello with nimony
nimk run                 # builds and runs bin/hello
nimk task greet          # runs the task declared in hello.nimk
nimk doctor
```

`nimk run` with arguments passes them to the program:

```sh
nimk run -- --verbose input.txt
```

`nimk nimble` writes `hello.nimble` next to the manifest if a tool needs the
file on disk; `.gitignore` keeps it out of the tree.
