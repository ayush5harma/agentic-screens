# Changelog

## 0.1.0 (2026-12-27)

First version: a BetterDisplay-free replacement for the author's earlier
agent-screen wrapper.

- `up`, `down`, `status`, `peek`, `need`, `wait-owner`, `resume`, `attach`,
  `detach`, `selftest`, with agent-screen's output lines, session rules and
  exit codes.
- One helper process per session owning a `CGVirtualDisplay` ("Agent Screen
  1".."4", 1920x1080, right of the main display), controlled over a Unix
  socket in the session's state directory.
- Session recording with ScreenCaptureKit to H.264 .mp4 plus a .json/.md
  timeline, into `AGENTIC_SCREENS_RECORDINGS_DIR` or `~/Movies/Agentic Screens`
  (`SC_AGENT_RECORDINGS_DIR` and `SC_ARTIFACTS_DIR` are also read, for the
  author's own machine configuration);
  survives other displays coming and going (stream restart, writer segments).
- Picture-in-picture with input mode (double-click; Esc leaves) and Cmd+click,
  forwarding with `CGEvent.postToPid` without moving the owner's cursor or
  changing the frontmost app.
- `scripts/build-app.sh` (AgenticScreens.app, LSUIElement, signed) and
  `scripts/agent-screen`, a shim with agent-screen's command line, `status`
  lines and selftest exit codes.
- Safety: windows and helper pids are acted on only while provably the
  session's own; stale sessions need a dead helper and are cleared only by
  `up` under the root lock; input mode never types into the owner's windows
  and never forwards Command+Q/W/N/T/M/H; the control socket serves only this
  user's agentic-screens; recording pauses while the owner holds the window
  and timelines drop URL queries.
- The Safari bridge (claude-for-safari) is optional: `up` stops looking at once
  when nothing listens, `AGENTIC_SCREENS_HUB=off` disables the lookup, and the
  selftest skips its bridge check when the hub does not answer.
- After `detach` focus returns to Terminal (`com.apple.Terminal`) by default
  when the app recorded at `attach` was Safari.
- Install is from source with `scripts/build-app.sh`; there is no installer
  script and no release pipeline yet.
