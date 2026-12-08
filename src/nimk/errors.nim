## Shared error value for nimk commands.

type
  ErrorKind* = enum
    ekUser      ## bad input or project state
    ekUsage     ## bad command line
    ekTool      ## pnak/nimony/git failed
    ekVerify    ## lock or hash drift
    ekConflict  ## destination already exists with other content
    ekInternal

  NimkError* = object
    kind*: ErrorKind
    message*: string
    ## Exit status to return instead of the kind's default, for a child
    ## process that already chose its own status.
    status*: int

func fail*(kind: ErrorKind; message: string): NimkError =
  NimkError(kind: kind, message: message, status: 0)

func userError*(message: string): NimkError = fail(ekUser, message)
func usageError*(message: string): NimkError = fail(ekUsage, message)
func toolError*(message: string): NimkError = fail(ekTool, message)
func verifyError*(message: string): NimkError = fail(ekVerify, message)
func conflictError*(message: string): NimkError = fail(ekConflict, message)
func childError*(message: string; status: int): NimkError =
  NimkError(kind: ekTool, message: message, status: status)

func exitCode*(e: NimkError): int =
  if e.status > 0:
    return e.status
  case e.kind
  of ekUser: 1
  of ekUsage: 2
  of ekTool: 3
  of ekVerify: 4
  of ekConflict: 5
  of ekInternal: 1

func `$`*(e: NimkError): string = e.message