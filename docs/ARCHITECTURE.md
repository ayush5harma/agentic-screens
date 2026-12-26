# Architecture

## Why a virtual display

A page in a background tab, a covered window or another Space is `hidden` to
Safari and throttled. Measured by the author on macOS 27.3 with Safari 27:

| | hidden page | page on an agent screen |
|---|---|---|
| ticks of a 100 ms timer in 5 s | 6 | 50 |
| `requestAnimationFrame` calls in 5 s | 1 | about 310 |

`agentic-screens selftest` re-checks the second column: it fails below 40 ticks
or 200 frames in 5 seconds.

## Processes

```
agentic-screens up <url>            (CLI: AppleScript, state, session rules)
   |  posix_spawn, own session, output to helper.log
   v
agentic-screens _helper ...         (one per session, accessory app)
   - CGVirtualDisplay "Agent Screen N", lives as long as the process
   - ScreenCaptureKit recorder, H.264 .mp4 segments
   - picture-in-picture panel and input forwarding
   - Unix socket <state root>/<session>/helper.sock
agentic-screens _watch ...          (one per session)
   - waits for the helper to exit, then closes a window left behind
```

`_helper` and `_watch` are internal subcommands.

The code is split in three targets:

| Target | Contents |
|---|---|
| `AgenticScreensCore` | pure logic: session rules, state, geometry, recording names, timeline, policies. Unit-tested. |
| `agentic-screens` | the CLI and the helper |
| `CVirtualDisplay` | declarations of CoreGraphics' private virtual-display classes |

## Safety rules

- The CLI touches Safari through `osascript`, so the calling terminal's
  Automation grant applies.
- It moves and closes only the exact window id it recorded, and only while
  Safari has the same process id as when the window was made. `up` takes a
  window only when exactly one new window shows the requested URL.
- A helper pid is signalled only while it has the kernel start time recorded at
  spawn and the expected executable name.
- The socket serves only processes of the same user running the same
  executable. The agent window can be set once.
- One helper owns the display, so when it dies the display goes with it. On
  SIGTERM, SIGINT or SIGHUP, when the WindowServer drops the display, or when
  Safari quits, it finishes the recording first and, with Accessibility, closes
  its window. The watcher covers a crash or SIGKILL.
- A helper nobody will `down` exits by itself: when `up` never handed it a
  window, or when its session state is gone.
- An `up` interrupted by SIGINT, SIGTERM or SIGHUP tears down its own session.
- `up` clears stale sessions, under a root lock: ones whose helper is gone or
  that never got a window (once older than the start-up window), and ones whose
  window is gone or predates a Safari restart. A helper that is merely slow to
  answer is left alone, unless `up` is asked to reuse that session's id.
  `status` only reports.

## State

`<state root>/<session>/state.json`, by default under
`~/.local/state/agentic-screens`, with snake_case field names (`session`,
`slot`, `screen`, `display_id`, `window_id`, `tab_id`, `url`, `created`,
`peek`, `attached`, `needed`, `helper_pid`, `helper_start` and others). It is
written atomically, updates take a per-session `flock`, and the session
directory is created with mode 0700. The helper keeps the timeline and
`helper.log` beside it.

After a session ends, its log is kept in `<state root>/logs/` (newest 20).
Recording files that could not be moved into place are kept in
`<state root>/orphans/`.

## Recorder

Observed on macOS 27.3: removing any display, such as another session's
`down`, stops running ScreenCaptureKit streams (-3805), and the movie writer
fed by one can fail at the same moment (-11800 or -16341). So the recorder
restarts its stream, writes 2-second fragments so a failed writer keeps all but
its last one, starts a new segment, and joins the segments at their wall-clock
offsets at the end, keeping timeline offsets correct. A display change can cost
about 2 seconds of video.

## Input forwarding

Events are addressed to the agent window and posted with `CGEvent.postToPid`.
This relies on private details measured on macOS 27.3: CGEvent field 51 (the
window AppKit delivers to), `CGEventSetWindowLocation`, and
`_AXUIElementGetWindow` to match an Accessibility element to a window number.
The behaviour is described in [REFERENCE.md](REFERENCE.md#picture-in-picture).

## Known gaps

- `CGVirtualDisplay` is private API. It is checked at run time (exit 3 if
  missing), but a macOS update could change it.
- Input forwarding uses the private details above.
- `AGENTIC_SCREENS_RESPONSIBLE=self` looks up the private function
  `responsibility_spawnattrs_setdisclaim` with `dlsym`; `up` fails if a macOS
  update removes it.
- Forwarded clicks carry Command while Safari is in the background.
- The blocked Command shortcuts are matched by US key position. On other
  layouts some of them may be forwarded.
- The full URL is passed to the helper as a command-line argument and stored in
  `state.json`. Only the timeline is redacted.
- A crashed or SIGKILLed helper's window sits on the owner's display until the
  watcher closes it, about half a second later. This path has not been
  exercised live.
- Safari may ask before closing a window with several tabs.
- A display appearing or disappearing can cost each running recording about 2
  seconds of video.
- If you open a window showing the same URL at the same instant as `up`, `up`
  fails without moving anything, and the agent's new window stays where Safari
  opened it.
- The new window briefly appears where Safari opens windows, as its front
  window, before it is moved. A Dock click on Safari lands in it while it
  exists.
- A new display briefly makes `loginwindow` read as the frontmost app; the tool
  waits up to 3 seconds.
- The selftest does not exercise leaving input mode by losing the keyboard, or
  the blocked shortcuts (the shortcut list is unit-tested).
- The x86_64 slice builds but has not been run.
