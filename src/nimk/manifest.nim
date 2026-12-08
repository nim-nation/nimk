## A deliberately small .nimble reader/editor.
##
## pnak parses .nimble with nifler. nimk only needs the `requires` lines and
## `srcDir` to edit manifests and to write/validate its lock. Dynamic requires
## (a `for` loop generating them) are out of scope and are reported as such.

import std/[os, paths, dirs, result, strutils, syncio]
import ./errors

type
  TaskKind* = enum
    taskUnsupported
    taskCommand
    taskEcho

  Task* = object
    name*: string
    description*: string
    kind*: TaskKind
    body*: string
    line*: int

  Requirement* = object
    spec*: string
    url*: string
    name*: string
    commit*: string
    line*: int

  Manifest* = object
    path*: string
    name*: string
    version*: string
    author*: string
    description*: string
    license*: string
    srcDir*: string
    binDir*: string
    backend*: string
    bins*: seq[string]
    tasks*: seq[Task]
    ## nimk-only: "nimony" (default) or "nim". Never copied to .nimble.
    compiler*: string
    compilerRequirement*: string
    isNimk*: bool
    requires*: seq[Requirement]

  Quoted = object
    value: string
    start: int
    finish: int
    closed: bool

  ExprTokenKind = enum
    etkString
    etkLPar
    etkRPar
    etkComma

  ExprToken = object
    kind: ExprTokenKind
    value: string

func isUrl*(s: string): bool =
  s.find("://") >= 0 or s.startsWith("git@") or s.startsWith("file:")

func deriveName*(spec: string): string =
  var u = spec
  let hash = u.find('#')
  if hash >= 0:
    u = u[0 ..< hash]
  let space = u.find({' ', '\t'})
  if space >= 0:
    u = u[0 ..< space]
  while u.len > 0 and u.endsWith("/"):
    u.setLen(u.len - 1)
  let slash = u.rfind('/')
  if slash >= 0:
    u = u[slash + 1 .. u.len - 1]
  elif u.startsWith("git@"):
    let colon = u.rfind(':')
    if colon >= 0:
      u = u[colon + 1 .. u.len - 1]
  if u.endsWith(".git"):
    u.setLen(u.len - 4)
  if u.len == 0:
    u = "package"
  u

proc parseRequirement*(spec: string): Requirement =
  result = Requirement()
  let s = spec.strip
  result.spec = s
  let sp = s.find({' ', '\t'})
  let head = if sp >= 0: s[0 ..< sp] else: s
  let hash = head.find('#')
  let stem = if hash >= 0: head[0 ..< hash] else: head
  if hash >= 0 and hash + 1 < head.len:
    result.commit = head[hash + 1 .. head.len - 1]
  if isUrl(stem):
    result.url = stem
    result.name = deriveName(stem)
  else:
    result.name = if stem.len > 0: stem else: "package"

func stripComment*(line: string): string =
  ## Drop a Nim `#` comment, keeping `#` inside string literals intact.
  result = ""
  var i = 0
  var inString = false
  while i < line.len:
    let c = line[i]
    if inString:
      result.add c
      if c == '\\' and i + 1 < line.len:
        result.add line[i + 1]
        inc i
      elif c == '"':
        inString = false
    elif c == '"':
      inString = true
      result.add c
    elif c == '#':
      break
    else:
      result.add c
    inc i

proc scanQuoted(line: string): seq[Quoted] =
  result = @[]
  var i = 0
  while i < line.len:
    if line[i] == '#':
      break
    if line[i] == '"':
      let start = i
      if i + 2 < line.len and line[i + 1] == '"' and line[i + 2] == '"':
        # Raw/triple-quoted strings are valid Nim but outside the literal
        # subset. Mark the rest invalid instead of splitting it into normal
        # strings (which used to make `"""a"""` look like three operands).
        result.add Quoted(value: "", start: start, finish: line.len,
                          closed: false)
        break
      inc i
      var v = ""
      var closed = false
      while i < line.len:
        let c = line[i]
        if c == '\\' and i + 1 < line.len:
          let n = line[i + 1]
          case n
          of 'n': v.add '\n'
          of 't': v.add '\t'
          of 'r': v.add '\r'
          of '"': v.add '"'
          of '\\': v.add '\\'
          else: v.add n
          i += 2
        elif c == '"':
          inc i
          closed = true
          break
        else:
          v.add c
          inc i
      result.add Quoted(value: v, start: start, finish: i, closed: closed)
    else:
      inc i

func isAssignment(t, key: string): bool =
  if not t.startsWith(key):
    return false
  let rest = t[key.len .. t.len - 1].strip
  rest.startsWith("=") or rest.startsWith(":")

func requiresStart(t: string): bool =
  t == "requires" or t.startsWith("requires ") or
    t.startsWith("requires\t") or t.startsWith("requires(")

func taskStart(t: string): bool =
  t == "task" or t.startsWith("task ") or t.startsWith("task\t")

func blockStart(t: string): bool =
  t.endsWith(":") and not taskStart(t)

func indentOf(line: string): int =
  result = 0
  while result < line.len and line[result] in {' ', '\t'}:
    inc result

func taskName(rest: string): string =
  var i = 0
  while i < rest.len and rest[i] notin {' ', '\t', ',', ':'}:
    inc i
  if i > 0:
    result = rest[0 ..< i]
  else:
    result = ""

proc skipWs(s: string; i: var int) =
  while i < s.len and s[i] in {' ', '\t'}:
    inc i

proc scanStringExprTokens(s: string; start: int;
                           tokens: var seq[ExprToken]): bool =
  ## Tokenize the literal-only subset of a Nim expression. Anything dynamic
  ## (identifiers, operators, calls other than grouping parentheses) fails.
  var i = start
  while i < s.len:
    let c = s[i]
    if c in {' ', '\t', '\n', '\r'}:
      inc i
    elif c == '(':
      tokens.add ExprToken(kind: etkLPar)
      inc i
    elif c == ')':
      tokens.add ExprToken(kind: etkRPar)
      inc i
    elif c == ',':
      tokens.add ExprToken(kind: etkComma)
      inc i
    elif c == '"':
      let qs = scanQuoted(s[i .. ^1])
      if qs.len == 0 or qs[0].start != 0 or not qs[0].closed:
        return false
      tokens.add ExprToken(kind: etkString, value: qs[0].value)
      i += qs[0].finish
    else:
      return false
  true

proc parseGroupedString(tokens: seq[ExprToken]; pos: var int; finish: int;
                        value: var string; callOperand = false): bool =
  ## One string literal, optionally wrapped in grouping parentheses. A comma
  ## inside parentheses makes a tuple, which is not a string operand. In a
  ## call argument list, parentheses are only grouping and commas split
  ## arguments, so the caller must pass the expression without its outer
  ## call parentheses.
  if pos >= finish:
    return false
  if tokens[pos].kind == etkString:
    value = tokens[pos].value
    inc pos
    # Adjacent strings are a nested command, never more operands.
    if pos < finish and tokens[pos].kind == etkString:
      return false
    return true
  if tokens[pos].kind != etkLPar:
    return false
  inc pos
  if not parseGroupedString(tokens, pos, finish, value, callOperand):
    return false
  if pos >= finish or tokens[pos].kind != etkRPar:
    return false
  inc pos
  if pos < finish and tokens[pos].kind == etkString:
    return false
  true

proc parseLiteralOperands(tokens: seq[ExprToken]; start, finish: int;
                          values: var seq[string];
                          callArgs = false): bool =
  ## Comma-separated string operands. `echo "a" "b"` (a nested command) and
  ## tuple operands are rejected instead of being flattened by accident.
  var pos = start
  if pos >= finish:
    return false
  while pos < finish:
    var value = ""
    if not parseGroupedString(tokens, pos, finish, value, callArgs):
      return false
    values.add value
    if pos >= finish:
      break
    if tokens[pos].kind != etkComma:
      return false
    inc pos
    if pos >= finish:
      break # trailing comma
  true

proc parseDirectLiterals(tokens: seq[ExprToken]; start, finish: int;
                         values: var seq[string]): bool =
  ## `requires` accepts direct string arguments only: parentheses would make a
  ## grouped/tupled expression and nifler does not expose those as arguments.
  var pos = start
  if pos >= finish:
    return true
  while pos < finish:
    if tokens[pos].kind != etkString:
      return false
    values.add tokens[pos].value
    inc pos
    if pos >= finish:
      break
    if tokens[pos].kind != etkComma:
      return false
    inc pos
    if pos >= finish:
      break # trailing comma
  true

proc matchingCallParen(tokens: seq[ExprToken]; start: int): int =
  ## For `name(...)`, return the closing paren that matches `tokens[start]`.
  result = -1
  if start >= tokens.len or tokens[start].kind != etkLPar:
    return
  var depth = 0
  var i = start
  while i < tokens.len:
    case tokens[i].kind
    of etkLPar: inc depth
    of etkRPar:
      dec depth
      if depth == 0:
        return i
    else: discard
    inc i

proc literalOperands(expr: string; isCall: bool;
                     values: var seq[string]): bool =
  var tokens: seq[ExprToken] = @[]
  if not scanStringExprTokens(expr, 0, tokens):
    return false
  if isCall:
    let close = matchingCallParen(tokens, 0)
    if close < 0 or close != tokens.len - 1:
      return false
    return parseLiteralOperands(tokens, 1, close, values, true)
  parseLiteralOperands(tokens, 0, tokens.len, values)

proc directLiteralOperands(expr: string; isCall: bool;
                           values: var seq[string]): bool =
  var tokens: seq[ExprToken] = @[]
  if not scanStringExprTokens(expr, 0, tokens):
    return false
  if isCall:
    let close = matchingCallParen(tokens, 0)
    if close < 0 or close != tokens.len - 1:
      return false
    return parseDirectLiterals(tokens, 1, close, values)
  parseDirectLiterals(tokens, 0, tokens.len, values)

proc bracketDelta(s: string): int =
  result = 0
  var inString = false
  var i = 0
  while i < s.len:
    let c = s[i]
    if inString:
      if c == '\\' and i + 1 < s.len:
        inc i
      elif c == '"':
        inString = false
    elif c == '"':
      inString = true
    elif c in {'[', '(', '{'}:
      inc result
    elif c in {']', ')', '}'}:
      dec result
    inc i

proc collectContinuation(lines: seq[string]; i: int; first: string):
    tuple[text: string; next: int] =
  ## Collect a top-level expression's indented or bracketed continuation.
  result = (text: "", next: i + 1)
  let base = indentOf(lines[i])
  var parts = @[first.strip]
  var depth = bracketDelta(first)
  var j = i + 1
  while j < lines.len:
    if lines[j].strip.len == 0:
      if depth > 0:
        inc j
        continue
      break
    let code = stripComment(lines[j]).strip
    let previous = parts[^1].strip
    let continuedOperator = previous.len > 0 and
      previous[^1] in {'&', '+', '*', '/', ',', '=', '(', '[', '{'}
    if depth <= 0 and indentOf(lines[j]) <= base and not continuedOperator:
      break
    parts.add code
    depth += bracketDelta(code)
    inc j
  (text: parts.join(" "), next: j)

proc assignmentTail(line, key: string): tuple[ok: bool; value: string] =
  let code = stripComment(line).strip
  if not code.startsWith(key):
    return (false, "")
  var rest = code[key.len .. ^1]
  if rest.len > 0 and rest[0] notin {' ', '\t', '=', ':'}:
    return (false, "")
  rest = rest.strip
  if rest.startsWith("="):
    return (true, rest[1 .. ^1].strip)
  if rest.startsWith(":"):
    return (true, rest[1 .. ^1].strip)
  (false, "")

proc allClosed(qs: seq[Quoted]): bool =
  for q in qs:
    if not q.closed:
      return false
  true

func withoutTrailingSemi(s: string): string =
  ## NIF treats a final `;` as a statement terminator, not as part of the
  ## expression. Only one is accepted; `a; b` stays invalid for this reader.
  result = s.strip
  if result.endsWith(";"):
    result.setLen(result.len - 1)
    result = result.strip

proc parseStringExpr(expr: string): tuple[ok: bool; value: string] =
  let s = expr.strip
  if s.len == 0 or s[0] != '"':
    return (false, "")
  let qs = scanQuoted(s)
  if qs.len == 1 and qs[0].start == 0 and qs[0].finish == s.len and
      qs[0].closed:
    return (true, qs[0].value)
  (false, "")

proc parseBinExpr(expr: string; values: var seq[string]): bool =
  ## The accepted forms are `"a"`, `["a", "b"]` and `@["a", "b"]`.
  ## Dynamic expressions are rejected atomically.
  let s = expr.strip
  if s.len == 0:
    return false
  var i = 0
  if s[i] == '"':
    let one = parseStringExpr(s)
    if not one.ok:
      return false
    values.add one.value
    return true
  if s[i] == '@':
    inc i
    skipWs(s, i)
  if i >= s.len or s[i] != '[':
    return false
  inc i
  while true:
    skipWs(s, i)
    if i >= s.len:
      return false
    if s[i] == ']':
      inc i
      break
    if s[i] != '"':
      return false
    let qs = scanQuoted(s[i .. ^1])
    if qs.len == 0 or qs[0].start != 0 or not qs[0].closed:
      return false
    values.add qs[0].value
    i += qs[0].finish
    skipWs(s, i)
    if i < s.len and s[i] == ',':
      inc i
    elif i < s.len and s[i] == ']':
      inc i
      break
    else:
      return false
  skipWs(s, i)
  i == s.len

proc taskBodyExpr(line: string; t: var Task) =
  let s = stripComment(line).strip
  if s.len == 0:
    return
  var head = ""
  var start = -1
  if s == "exec" or (s.startsWith("exec") and s.len > 4 and
                     s[4] in {' ', '\t', '('}):
    head = "exec"
    start = 4
  elif s == "echo" or (s.startsWith("echo") and s.len > 4 and
                       s[4] in {' ', '\t', '('}):
    head = "echo"
    start = 4
  if start < 0:
    return
  # `echo(...)` is a call: commas split arguments. `echo (...)` is a command:
  # the parenthesized expression is one operand and a comma would make a
  # tuple, which is not an executable literal operand.
  let isCall = start < s.len and s[start] == '('
  var values: seq[string] = @[]
  if not literalOperands(s[start .. ^1], isCall, values):
    return
  if head == "exec":
    if values.len == 1:
      t.kind = taskCommand
      t.body = values[0]
  elif values.len > 0:
    t.kind = taskEcho
    for value in values:
      t.body.add value

proc parseTaskAt*(lines: seq[string]; i: var int; lineNo: int): Task =
  ## Parse one `task` declaration starting at `lines[i]`. The caller advances
  ## `i` past the block body so nested manifest-looking lines stay inert.
  let line = lines[i]
  let code = stripComment(line)
  let t = code.strip
  result = Task(line: lineNo)
  if not (t == "task" or t.startsWith("task ") or t.startsWith("task\t")):
    return
  var rest = t[4 .. ^1].strip
  var p = 0
  let nameStart = p
  while p < rest.len and rest[p] notin {' ', '\t', ',', ':'}:
    inc p
  if p == nameStart:
    return
  result.name = rest[nameStart ..< p]
  skipWs(rest, p)
  if p >= rest.len or rest[p] != ',':
    return
  inc p
  skipWs(rest, p)
  if p >= rest.len or rest[p] != '"':
    return
  let descriptionQuoted = scanQuoted(rest[p .. ^1])
  if descriptionQuoted.len == 0 or descriptionQuoted[0].start != 0 or
     not descriptionQuoted[0].closed:
    return
  result.description = descriptionQuoted[0].value
  p += descriptionQuoted[0].finish
  skipWs(rest, p)
  if p < rest.len and rest[p] == ',':
    inc p
    skipWs(rest, p)
    if p >= rest.len or rest[p] != '"':
      return
    let commandQuoted = scanQuoted(rest[p .. ^1])
    if commandQuoted.len != 1 or commandQuoted[0].start != 0 or
       not commandQuoted[0].closed:
      return
    p += commandQuoted[0].finish
    skipWs(rest, p)
    if p < rest.len and rest[p] == ';':
      inc p
      skipWs(rest, p)
    if p == rest.len:
      result.kind = taskCommand
      result.body = commandQuoted[0].value
    return
  if p >= rest.len or rest[p] != ':':
    return
  inc p
  let inline = rest[p .. ^1].strip
  var bodyLines: seq[string] = @[]
  if inline.len > 0:
    bodyLines.add inline
  let baseIndent = indentOf(line)
  var j = i + 1
  while j < lines.len:
    if lines[j].strip.len == 0:
      inc j
      continue
    if indentOf(lines[j]) <= baseIndent:
      break
    bodyLines.add lines[j]
    inc j
  i = j - 1
  var statements: seq[string] = @[]
  var k = 0
  while k < bodyLines.len:
    let s = stripComment(bodyLines[k]).strip
    if s.len == 0:
      inc k
      continue
    let collected = collectContinuation(bodyLines, k, s)
    var statement = collected.text
    # A trailing semicolon terminates one statement; an inner semicolon
    # still makes the body unsupported.
    if statement.endsWith(";"):
      statement.setLen(statement.len - 1)
      statement = statement.strip
    statements.add statement
    k = collected.next
  if statements.len == 1:
    taskBodyExpr(statements[0], result)
  # Multiple statements and arbitrary NimScript stay unsupported.

proc parseManifestText*(text, p: string): Manifest =
  result = Manifest(path: p)
  let (_, nm, _) = splitFile(path(p))
  result.name = $nm
  let lines = text.splitLines()
  var i = 0
  var blockIndent = -1
  while i < lines.len:
    let line = lines[i]
    let code = stripComment(line)
    let t = code.strip
    if t.len == 0:
      inc i
      continue
    let indentation = indentOf(line)
    if blockIndent >= 0:
      if indentation > blockIndent:
        inc i
        continue
      blockIndent = -1
    if blockStart(t):
      blockIndent = indentation
      inc i
      continue
    if taskStart(t):
      result.tasks.add parseTaskAt(lines, i, i + 1)
      inc i
      continue
    if requiresStart(t):
      let isCall = t.len > 8 and t[8] == '('
      let first = t[8 .. ^1]
      let collected = collectContinuation(lines, i, first)
      let expr = withoutTrailingSemi(collected.text)
      var specs: seq[string] = @[]
      if directLiteralOperands(expr, isCall, specs):
        for spec in specs:
          var r = parseRequirement(spec)
          if r.name == "nim":
            result.compilerRequirement = r.spec
          elif r.name.len > 0:
            r.line = i + 1
            result.requires.add r
      i = collected.next
      continue
    var matched = false
    for key in ["name", "version", "author", "description", "license",
                "srcDir", "binDir", "backend", "compiler", "bin"]:
      let tail = assignmentTail(line, key)
      if tail.ok:
        matched = true
        let collected = collectContinuation(lines, i, tail.value)
        let valueText = withoutTrailingSemi(collected.text)
        if key == "bin":
          var values: seq[string] = @[]
          if parseBinExpr(valueText, values):
            result.bins = values
          else:
            result.bins = @[]
        else:
          let value = parseStringExpr(valueText)
          case key
          of "name": result.name = (if value.ok: value.value else: "")
          of "version": result.version = (if value.ok: value.value else: "")
          of "author": result.author = (if value.ok: value.value else: "")
          of "description":
            result.description = (if value.ok: value.value else: "")
          of "license": result.license = (if value.ok: value.value else: "")
          of "srcDir": result.srcDir = (if value.ok: value.value else: "")
          of "binDir": result.binDir = (if value.ok: value.value else: "")
          of "backend": result.backend = (if value.ok: value.value else: "")
          of "compiler": result.compiler = (if value.ok: value.value else: "")
          else: discard
        i = collected.next
        break
    if matched:
      continue
    inc i

proc parseManifest*(p: string): Result[Manifest, NimkError] =
  try:
    let text = readFile(p)
    result = ok(parseManifestText(text, p))
  except:
    result = err(userError("cannot read manifest " & p))

proc findManifest*(root: string): Result[string, NimkError] =
  try:
    var nimkFiles: seq[string] = @[]
    var nimbleFiles: seq[string] = @[]
    for kind, p in walkDir(path(root), relative = true):
      let n = $p
      if kind != pcFile:
        continue
      if n.endsWith(".nimk") and n != "nimk.lock.nimk":
        nimkFiles.add joinPath(root, n)
      elif n.endsWith(".nimble") and n != "nimk.lock.nimble":
        nimbleFiles.add joinPath(root, n)
    if nimkFiles.len == 1:
      return ok(nimkFiles[0])
    if nimkFiles.len > 1:
      return err(userError("multiple .nimk manifests in " & root))
    if nimbleFiles.len == 0:
      result = err(userError("no .nimk or .nimble manifest in " & root))
    elif nimbleFiles.len > 1:
      result = err(userError("multiple .nimble manifests in " & root & "; use a single root manifest"))
    else:
      result = ok(nimbleFiles[0])
  except:
    result = err(userError("cannot scan " & root))

proc appendRequire*(p, spec: string): Result[bool, NimkError] =
  try:
    let text = readFile(p)
    let m = parseManifestText(text, p)
    for r in m.requires:
      if r.spec == spec:
        return ok(false)
      if deriveName(spec) == r.name:
        return err(conflictError("package " & deriveName(spec) &
                                 " is already required as " & r.spec))
    var updated = text
    if updated.len > 0 and not updated.endsWith("\n"):
      updated.add '\n'
    updated.add "requires " & escape(spec) & "\n"
    writeFile(p, updated)
    result = ok(true)
  except:
    result = err(userError("cannot edit " & p))

proc removeRequire*(p, name: string): Result[bool, NimkError] =
  try:
    let text = readFile(p)
    let lines = text.splitLines()
    var keptLines: seq[string] = @[]
    var changed = false
    var i = 0
    while i < lines.len:
      let line = lines[i]
      let t = stripComment(line).strip
      if taskStart(t):
        var next = i
        discard parseTaskAt(lines, next, i + 1)
        for j in i .. next:
          keptLines.add lines[j]
        i = next + 1
        continue
      if t.len > 0 and blockStart(t):
        let base = indentOf(line)
        keptLines.add line
        inc i
        while i < lines.len:
          if lines[i].strip.len > 0 and indentOf(lines[i]) <= base:
            break
          keptLines.add lines[i]
          inc i
        continue
      if not requiresStart(t):
        keptLines.add line
        inc i
        continue
      let isCall = t.len > 8 and t[8] == '('
      let first = t[8 .. ^1]
      let collected = collectContinuation(lines, i, first)
      let expr = withoutTrailingSemi(collected.text)
      var specs: seq[string] = @[]
      if not directLiteralOperands(expr, isCall, specs):
        for j in i ..< collected.next:
          keptLines.add lines[j]
        i = collected.next
        continue
      var keptSpecs: seq[string] = @[]
      var removed = false
      for spec in specs:
        if deriveName(spec) == name:
          removed = true
        else:
          keptSpecs.add spec
      if removed:
        changed = true
        if keptSpecs.len > 0:
          var indent = ""
          for c in line:
            if c == ' ' or c == '\t': indent.add c
            else: break
          var rebuilt = indent & "requires "
          for j, spec in keptSpecs:
            if j > 0: rebuilt.add ", "
            rebuilt.add escape(spec)
          keptLines.add rebuilt
      else:
        for j in i ..< collected.next:
          keptLines.add lines[j]
      i = collected.next
    if changed:
      var text2 = keptLines.join("\n")
      if text2.len > 0 and not text2.endsWith("\n"):
        text2.add '\n'
      writeFile(p, text2)
    result = ok(changed)
  except:
    result = err(userError("cannot edit " & p))

proc directNames*(m: Manifest): seq[string] =
  result = @[]
  for r in m.requires:
    if r.name.len > 0:
      result.add r.name