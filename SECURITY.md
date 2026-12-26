# Security policy

## Reporting a vulnerability

Please report security problems privately through GitHub: open the
**Security** tab of
[ayush5harma/agentic-screens](https://github.com/ayush5harma/agentic-screens)
and choose **Report a vulnerability**
([direct link](https://github.com/ayush5harma/agentic-screens/security/advisories/new)).
Do not open a public issue or pull request with the details. If the button is
not there, open an issue that asks for a private channel and says nothing else.

Include what you found, the file and revision, how to reproduce it and what an
attacker could do with it. There is no promised response time. Fixes go to
`main`; there are no maintained release branches.

## What the tool is trusted with

| Grant | What the tool does with it |
|---|---|
| Screen & System Audio Recording | records its own virtual display (video only) and mirrors it in the picture-in-picture |
| Accessibility | posts your picture-in-picture input to Safari, and reads, focuses and closes Safari windows |
| Automation: control Safari | opens, moves, reads and closes windows; `selftest` also runs JavaScript in its own test page |

These grants allow much more than the tool does, so a flaw that lets it record,
type into or close something other than its own agent window is a serious one.

By default the grants belong to the terminal app that runs the command. With
`AGENTIC_SCREENS_RESPONSIBLE=self` they belong to AgenticScreens.app, and any
program running as you can use them by calling its command line.

## In scope

- Recording, typing into or closing anything but the agent's screen and window.
- Another user, or another program, using a helper's control socket.
- Credentials or other private data reaching a timeline, a log or a file that
  another user can read.
- Command or AppleScript injection through a URL, session id or message.

## Known and documented

These are limits of the current design. Improvements are welcome as ordinary
issues.

- The full URL is passed to the helper on its command line, so other processes
  can see it while the session runs, and it is stored in the session's
  `state.json`. Only the timeline is redacted.
- Input typed through the picture-in-picture is recorded. Recording pauses only
  for `attach`.
- The video shows whatever the agent's page shows.
- With `AGENTIC_SCREENS_DEBUG_EVENTS=1`, the helper log records forwarded key
  codes.
- Blocked Command shortcuts are matched by US key position.
- The tool uses private macOS APIs.
