# hello

A minimal project with a `<pkg>.nimk` manifest. Nothing here is generated: the
only manifest in the tree is `hello.nimk`.

```sh
cd examples/hello
nimk install            # renders hello.nimble, runs pnak fetch
nimony c -r src/hello.nim
nimk doctor
```

`nimk nimble` writes `hello.nimble` next to the manifest if a tool needs the
file on disk; `.gitignore` keeps it out of the tree.