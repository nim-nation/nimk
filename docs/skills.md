# Skills

A package ships one or more skills:

```text
stratus/
  skills/
    nimony-http/
      SKILL.md
      references/
```

`SKILL.md` starts with a `---` frontmatter block. The **directory name** is the
skill ID (kebab-case); `name` is a display label and `description` is required
so agents can discover it.

`nimk` copies the whole skill directory to:

```text
<project>/.agents/skills/<id>/
```

OpenCode also reads `.opencode/skills` (native, higher precedence) and
`.claude/skills`; nimk warns when one of those would shadow the installed
skill. The destination is `.agents/skills`; copies are used, never symlinks.

`.agents/skills` is the destination. `NIMK_SKILLS_DIRS` (colon separated) adds
extra directories for the rare project that also keeps a shared or vendored
skills tree; it is not the default and it is not a config file.

The installed set is tracked in `.agents/nimk.lock.json` (nimk leaves
`.agents/.skill-lock.json` alone). The hash is SHA-256 over sorted entries
`relpath \0 size \0 bytes`, excluding `.git`; `.agents/skills` is not executed
or trusted.

`nimk skills verify` checks the hashes and untracked skill directories;
`update` reinstalls from the package's current commit; `remove` asks for
`--force` when the local copy has edits.

Only direct dependencies are offered during `nimk install`: `--skills` installs
without prompting, `--no-skills` skips, and in a terminal nimk asks (default
no). `--yes` alone never installs skills.