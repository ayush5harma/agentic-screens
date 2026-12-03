# agentic-screens

A virtual display of its own for an AI agent's Safari window, so the agent
can drive a page that must be *visible* (live device streams, video, anything
gated on `document.visibilityState`) without touching the screen the human is
using, and a recording of every session for later review.

It uses CoreGraphics' own virtual displays (`CGVirtualDisplay`, the API macOS
uses for AirPlay and Sidecar), records every session, and offers a
picture-in-picture you can type and click into.

`agent-screen` was the author's earlier, unpublished wrapper around
BetterDisplay. This project replaces it, and `scripts/agent-screen` keeps its
command line for scripts written against it. If you never used it, skip the
section "For agent-screen users".

The one optional integration is the Safari bridge: the claude-for-safari
browser extension and its local hub
(https://github.com/ayush5harma/claude-for-safari). `up` asks the hub for the
agent tab's id and prints it as `tab_id=`. Without the bridge everything else
works and `tab_id=` is empty; `AGENTIC_SCREENS_HUB=off` stops `up` from
looking for it.

## Why

A page an agent drives in a background tab, or in a window behind the
owner's or on another Space, is `hidden` and throttled: a 100 ms timer ticks 6
times in 5 s instead of 48, `requestAnimationFrame` fires once instead of
~300, and a page that streams a remote device stalls before its first
frame. A window on
a screen nobody looks at is drawn and not throttled. agent-screen got that
screen from BetterDisplay (an app, a Pro licence for the PiP, nothing on a
Mac without it). agentic-screens makes the screen itself.

Measured here (macOS 27.3, Safari 27): the agent page on "Agent Screen 1"
reports `visible`, 50 timer ticks and 310 animation frames in 5 s, while the
owner's terminal stays frontmost.

## How it works

```
agentic-screens up <url>            (CLI: AppleScript, state, session rules)
   |  posix_spawn, own session, stdio -> helper.log
   v
agentic-screens _helper ...         (one per session, NSApplication accessory)
   - CGVirtualDisplay "Agent Screen N"   lives exactly as long as the process
   - Recorder: ScreenCaptureKit -> H.264 .mp4 segments
   - PiP panel + input forwarding (on `peek on`)
   - Unix socket ~/.local/state/agentic-screens/<session>/helper.sock
```

- **One helper process per session** owns the display, the recorder and the
  PiP. If it dies, its display disappears with it: no screen is ever left
  behind. On SIGTERM (or if the WindowServer drops the display, or Safari
  quits) it finishes the recording and closes its Safari window through
  Accessibility before it goes, so the window does not land on the owner's
  display. For a crash or SIGKILL, a small watcher process started by `up`
  (`_watch`, kqueue NOTE_EXIT on the helper) closes the window by its exact
  id; macOS will already have moved it to a remaining display (the owner's)
  for that moment. A helper nobody will `down` exits by itself: when the `up`
  that started it never handed over a window, or when its state is gone.
- **The CLI** does everything that touches Safari through `osascript`, so the
  calling terminal's Automation grant applies, exactly as with agent-screen.
  It only ever moves or closes the exact window id it recorded, only inside
  the Safari process that made it, and `up` takes a window only when exactly
  one new window shows the requested URL. A helper pid is signalled only
  while it still has the kernel start time and executable recorded at spawn.
- **Stale sessions** (no socket, ENOENT or ECONNREFUSED, and the helper
  process gone; never just "slow to answer") are cleared only by `up`, under
  the root lock, and only once older than the start-up window; `status` only
  reports them. An `up` interrupted by SIGINT or SIGTERM tears its own
  half-made session down.
- **The socket** serves only peers running as the same user from the same
  executable; each client gets a thread, `status` is answered from a snapshot
  without waiting for the helper's main thread, and the agent window can be
  set once.
- **State**: `~/.local/state/agentic-screens/<session>/state.json`
  (agent-screen's snake_case fields: `session`, `slot`, `screen`,
  `display_id`, `window_id`, `tab_id`, `url`, `created`, `peek`, `attached`,
  `prev_front`, `needed`, `needed_at`, `released`, `waiting`, `helper_pid`,
  `helper_start`, ...), written atomically under a per-session `flock`; only
  `up` creates a session directory. The helper keeps the
  timeline beside it. Helper logs outlive their session in
  `~/.local/state/agentic-screens/logs/` (newest 20).
- **Screens**: "Agent Screen 1".."4", 1920x1080, HiDPI off, screen k at
  `x = mainWidth + (k-1) * 1920, y = 0`, as agent-screen asked BetterDisplay
  for. A fifth `up` exits 4.

## Install

Requires macOS 14 or later (arm64; `AGENTIC_SCREENS_UNIVERSAL=1` adds x86_64)
and Xcode or the Swift 6 toolchain.

```sh
scripts/build-app.sh                       # -> dist/AgenticScreens.app (ad-hoc signed)
AGENTIC_SCREENS_CODESIGN_IDENTITY="Developer ID Application: ..." scripts/build-app.sh
cp -R dist/AgenticScreens.app /Applications/
mkdir -p ~/.local/bin
ln -sf /Applications/AgenticScreens.app/Contents/MacOS/agentic-screens ~/.local/bin/agentic-screens
agentic-screens selftest
```

`~/.local/bin` must be on your `PATH`. `selftest` opens a Safari window on a
stand-in display and closes it again (see Selftest); the bridge step is
skipped when the optional bridge is not running.

The CLI resolves its own path through the symlink, so the helper always runs
from inside the bundle.

Callers written for agent-screen: see "For agent-screen users".

## Permissions

| Grant | Needed for | Without it |
|---|---|---|
| Automation: control Safari (the terminal) | opening, moving, closing the window | `up` fails; `selftest` says `-1743` and where to allow it |
| Screen & System Audio Recording | the recording, the PiP mirror | recording is off (`up` says why), the PiP is black with the pane named in it; nothing ever prompts |
| Accessibility | PiP input forwarding, closing the window on SIGTERM | double-click and Cmd+click on the PiP show "input needs Accessibility: ..." and do nothing |

Whose grant? `AGENTIC_SCREENS_RESPONSIBLE=caller` (default): the helper runs
under the calling terminal's grants (Terminal, iTerm, ...), which the
terminals agents run in usually have already. `AGENTIC_SCREENS_RESPONSIBLE=self`:
the helper is its own responsible process, so the grants belong to
AgenticScreens.app and work the same from any terminal; grants are keyed to
the code signature, so sign with a stable identity
(`AGENTIC_SCREENS_CODESIGN_IDENTITY`) or grant again after each ad-hoc build.
Missing grants are detected with `CGPreflightScreenCaptureAccess` and
`AXIsProcessTrusted`, which never prompt.

The selftest reads its test page through Safari's "Allow JavaScript from
Apple Events" when it is on, and from the tab title when it is not.

## Commands

```
agentic-screens [--session <id>] [--no-record] <command>
  up <url>          take a free screen, open <url> in a new Safari window on
                    it, start recording; prints session=, window_id=, tab_id=,
                    url= (tab_id: the optional claude-for-safari bridge's
                    id, empty without it; AGENTIC_SCREENS_HUB=off skips it)
  peek [on|off]     the PiP on the owner's display (default on)
  down              finish the recording, close the window, release the
                    screen; prints recording= and timeline=
  status            every session, or the named one (read-only)
  need "<what>"     the agent asks the owner: peek on, a notification
  wait-owner [s]    block (default 900 s) until detach or resume; exit 5 on timeout
  attach / detach   the owner takes the window onto their display / hands it back
  resume            release a wait-owner without attaching
  selftest          the whole path on a stand-in owner display
```

Session selection is agent-screen's: `--session`, else `AGENTIC_SCREENS_SESSION`
or `AGENT_SCREEN_SESSION`; with none, the only session; with several, exit 2
listing them, except that `attach` and `peek` take the one session waiting on
the owner (`need`) and `detach` the one attached. Exit codes: 0 ok, 1 failed,
2 usage or ambiguous, 3 virtual displays unavailable, 4 all screens busy or
the session already has a window, 5 wait-owner timed out.

Environment knobs: `AGENTIC_SCREENS_STATE_DIR`, `AGENTIC_SCREENS_FPS` (5),
`AGENTIC_SCREENS_RECORD=0`, `AGENTIC_SCREENS_RECORDINGS_DIR`,
`AGENTIC_SCREENS_OWNER_DISPLAY` (a `CGDirectDisplayID` for the PiP and
`attach`; the main display by default), `AGENTIC_SCREENS_NOTIFY=0`,
`AGENTIC_SCREENS_RECORD_ATTACHED=1`, `AGENTIC_SCREENS_RESPONSIBLE`,
`AGENTIC_SCREENS_FALLBACK_FRONT` (the app activated after `detach` when the one
recorded at `attach` was Safari; `com.apple.Terminal`),
`AGENTIC_SCREENS_HUB` (the bridge hub's URL, `http://127.0.0.1:29170` by
default; `off` disables the lookup), `AGENTIC_SCREENS_TAB_WAIT` (15 s),
`AGENTIC_SCREENS_LOCK_WAIT` (60 s), `AGENTIC_SCREENS_HELPER_WAIT` (15 s),
`AGENTIC_SCREENS_POLL` (2 s), `AGENTIC_SCREENS_FINALIZE_WAIT` (120 s),
`AGENTIC_SCREENS_DEBUG_EVENTS=1` (log every event
the helper receives).

## Recordings

From `up` until `down`, the agent screen is recorded with ScreenCaptureKit
into H.264 at 5 fps (`AGENTIC_SCREENS_FPS`), about 1.5 Mbit/s while the screen
changes and next to nothing while it does not. Turn it off with `--no-record`
or `AGENTIC_SCREENS_RECORD=0`.

Privacy defaults: while the owner holds the window (`attach` until
`detach`), nothing is recorded: the video shows black for the gap and the
timeline says why, so a login or a 2FA code typed there never reaches a synced
folder. `AGENTIC_SCREENS_RECORD_ATTACHED=1` records the agent window during
that time instead (never the owner's display around it). The timeline keeps
the URL's scheme, host, port and path only: no credentials, query or
fragment.

Where: set `AGENTIC_SCREENS_RECORDINGS_DIR`; the default is
`~/Movies/Agentic Screens`. The lookup chain below also reads
`SC_AGENT_RECORDINGS_DIR` and `SC_ARTIFACTS_DIR` (and
`/etc/system-config/paths.env`); those exist for the author's own machine
configuration and can be ignored. The first that is set wins:

1. `AGENTIC_SCREENS_RECORDINGS_DIR`
2. `SC_AGENT_RECORDINGS_DIR`
3. `$SC_ARTIFACTS_DIR/Agent Screen Recordings`, with `SC_ARTIFACTS_DIR` from the
   environment or from `/etc/system-config/paths.env` (`KEY=VALUE` lines)
4. `~/Movies/Agentic Screens`

Files: `YYYY-MM-DD_HHMM_<session>_<host>.mp4`, plus `.json` and `.md` with the
same name: the timeline (session, redacted url, start, end, and every `up`, `peek`,
`need`, `attach`, `detach`, `resume`, `released`, input mode on/off, Cmd+click
and `down`, each with its offset into the video). Nothing is ever replaced (a
taken name gets `-2`, `-3`...). The movie is written in the session's state
directory and renamed (or copied under a hidden `.part` name, then renamed)
into place at `down`, so a synced Drive folder never uploads half a file.

Measured on macOS 27.3: removing any display (another session's `down`)
stops every running ScreenCaptureKit stream (-3805), and the writer fed by it
fails at a display change (AVFoundation -11800 / -16341, with the hardware and
the software H.264 encoder alike), sometimes only at the final
`finishWriting`. The recorder restarts its stream, writes 2-second fragments
so a failed writer keeps all but its last fragment, starts a new segment
(and, at `down`, holds the last picture in a short tail segment), and joins
the segments at their wall-clock offsets, so timeline offsets still match the
video. A display change can therefore cost up to about 2 s of video.

## The picture-in-picture

`peek on` (and `need`) opens a floating panel at the bottom right of the
owner's display: a live 16:9 mirror of the agent screen, resizable, that does
not activate anything when it opens.

- **Double-click** it: input mode (orange border, "input mode — Esc or
  double-click to leave"). Clicks, drags, scrolls and typed keys go to the
  agent window at the matching point. **Esc** or another double-click leaves.
- **Cmd+click** forwards one click without entering input mode.

Safety rails on input mode: it refuses to start unless the agent window can
be made Safari's main window, and before every key it checks that it still is
(otherwise the key is dropped and input mode ends), so typing never lands in
one of the owner's Safari windows. Command+Q, W (with Shift or Option too), N,
T, M and H are never forwarded: they act on Safari as a whole. Input mode ends
as soon as the PiP loses the keyboard (the owner clicked elsewhere).

What moves, measured by the selftest (macOS 27.3, Safari 27):

| | moves? |
|---|---|
| the owner's mouse cursor | no (events go to Safari's queue with `CGEvent.postToPid`, never through the HID system) |
| the frontmost app | no |
| the keyboard focus | yes, in input mode only: the PiP panel becomes the key window so it can take the typing; leaving input mode hands it back |
| Safari's main window | set to the agent window during input mode (it already is after `up`), the previous one restored on leaving |
| Safari's windows on the owner's display | not touched: nothing is activated or raised (the frontmost app was checked, the window stacking was not) |

The catch: WebKit drops a plain click sent to Safari while Safari is not the
active app (AppKit treats it as the click that activates the app), with or
without the window made key first. A click carrying the Command modifier is
delivered (AppKit's act-on-a-background-window path; the page gets a trusted
event). So while Safari is in the background, forwarded clicks and drags carry
Command: the page sees `metaKey`, and a **link opens in a new background tab
instead of navigating**. Buttons, form fields, checkboxes, canvases and device
streams behave normally. Keys and scrolling are delivered as they are. If
Safari happens to be the active app, clicks go plain. To follow a link without
the new tab, `attach` the window instead.

## Selftest

`agentic-screens selftest` runs everything without touching the owner's
display: it creates a stand-in "owner" virtual display (left of the main
one) for the PiP and `attach`, opens a local page that counts timer ticks,
animation frames, clicks and keys, and records into a temporary directory.
It checks: the agent screen appears, the window lies on it, the frontmost app
does not change, the page is visible and not throttled, the PiP sits on the
stand-in display and its mirror is not blank, a synthetic double-click on
the PiP enters input mode, a forwarded click and key reach the page, Esc
leaves, Cmd+click forwards one click, the cursor and frontmost app did not
move, attach/detach round-trip with focus restored, need / wait-owner / resume,
two concurrent sessions get screens 1 and 2, and `down` removes the displays
and leaves a playable mp4 and its timeline, with the attach gap marked and the
URL's query dropped. One `ok|FAIL|SKIP <check>` line each. A missing grant
turns its checks into SKIP lines naming the grant. The bridge check (the
agent tab got a `tab_id=`) is a SKIP too when the optional bridge hub does not
answer or `AGENTIC_SCREENS_HUB=off`; it is a FAIL only when the hub answers
but does not list the tab.

It runs in a state root of its own (under the temporary directory) with
display product ids of its own, so it never sees, clears or counts another
agent's sessions. Its exit status keeps agent-screen's meaning, the code of
the first failure: 0 ok, 3 virtual displays unavailable, 4 busy, 11 the
screen never appeared, 12 Safari automation denied (-1743), 13 the bridge
answered but did not list the tab (SKIP, exit 0, when it does not answer), 14 the page is not visible or is throttled, 15 the PiP is
blank, 16 the PiP could not be found or captured, 1 anything else. Like
agent-screen it records its verdict (`epoch<TAB>code<TAB>reason`) in
`~/.local/state/agentic-screens-selftest.tsv`, except for a busy run. Every window and display it makes is closed on every exit
path, Ctrl-C included. Safari is activated only by the attach check, on the
stand-in display.

## For agent-screen users

`scripts/agent-screen` is a shim with agent-screen's command line, `status`
lines and selftest exit codes. To switch existing callers over, put it on
`PATH` ahead of the BetterDisplay version (it is never installed over it).
How this project compares with agent-screen + BetterDisplay:

| Feature | agent-screen + BetterDisplay | agentic-screens | Verified how |
|---|---|---|---|
| A visible, unthrottled screen per session | BetterDisplay virtual screen | `CGVirtualDisplay` owned by the session's helper | selftest: visible, 50 ticks / 310 rAF in 5 s |
| Up to 4, side by side right of main | yes, exit 4 beyond | same placement, exit 4 | selftest: two sessions get Agent Screen 1 and 2; by hand: a fifth `up` exits 4 |
| 1920x1080, HiDPI off | yes | yes | selftest window bounds; NSScreen (2560,360,1920,1080) |
| `up` output lines | `session= window_id= tab_id= url=` | identical | selftest; shim run |
| tab id from the Safari bridge hub | yes | yes, same retry and new-window logic; optional, no wait when nothing listens | selftest |
| Focus kept on `up` | yes | yes | selftest: frontmost unchanged |
| Session rules, exit 2/3/4/5 | yes | same | unit tests; shim run (2, 4); selftest (5) |
| need / wait-owner / resume | yes | yes, plus a `waiting` flag | selftest round trip |
| attach / detach | main display, focus restored | owner display (main or `AGENTIC_SCREENS_OWNER_DISPLAY`), focus restored | selftest on the stand-in display |
| PiP | BetterDisplay Pro feature (licence) | built in, no licence | selftest: mirror not blank (helper frame and `screencapture -l`) |
| Click into the PiP | Cmd+click into BetterDisplay's PiP | Cmd+click forwards one click | selftest |
| Input mode (keys, drags, scroll) | not available | double-click; links open in a new tab unless Safari is active (above); Command shortcuts on all of Safari blocked | selftest: click and key reach the page; blocked shortcuts by unit test only |
| Recording + timeline | none | mp4 + .json/.md; paused while attached; URL query dropped | selftest: playable mp4 spanning the session, timeline with need, attach gap, no query |
| A crashed backend | BetterDisplay screen stays connected | the display goes with the helper; on SIGTERM the helper closes its window first; on a crash the watcher closes it | SIGTERM path run by hand; crash/SIGKILL path not exercised (it would put the window on the owner's display for that moment) |
| Backend absent | exit 3 (BetterDisplay not installed) | exit 3 (`CGVirtualDisplay` missing) | code path only |
| `selftest` | BetterDisplay CLI, Pro, PiP; exit 10-17; verdict file | stand-in owner display, own state root; ok/FAIL/SKIP lines; agent-screen's exit codes (11-16; 10 and 17 cannot happen); verdict file | ran it |
| Peek window title | BetterDisplay's | "Agent Screen N — <session>" | |
| `status` output | screen, window, url, age, peek, attached, needed | the same lines; through the shim nothing else, otherwise plus helper, input mode, recording, waiting | by hand through the shim |

## Known gaps

- `CGVirtualDisplay` is private API. It is checked at runtime (exit 3 if
  missing) but a macOS update could change it.
- Input forwarding relies on two private details measured on macOS 27.3:
  CGEvent field 51 (the window AppKit delivers to) and `CGEventSetWindowLocation`.
- The helper's Screen Recording grant can be made its own with
  `AGENTIC_SCREENS_RESPONSIBLE=self`, which looks up the private function
  `responsibility_spawnattrs_setdisclaim` with `dlsym` (`Spawn.swift`); it
  fails at spawn if a macOS update removes it.
- Forwarded clicks carry Command while Safari is in the background (links open
  in a new tab); see above.
- A crashed or SIGKILLed helper's window sits on the owner's display until the
  watcher closes it (about half a second; not exercised live). Safari may ask
  before closing a window with several tabs when the helper closes it on
  SIGTERM through its close button.
- A display coming or going (another session's `up` or `down`) can cost up to
  about 2 s of each running session's video (see Recordings).
- `up` fails without touching anything if the owner opens a window showing
  the same URL at the same instant; the agent's new window then stays where
  Safari opened it.
- The resign-key exit from input mode and the blocked Command shortcuts are
  not exercised by the selftest (testing them live would mean clicking into
  or sending Cmd+Q/W to the owner's apps); the shortcut list is unit-tested.
- Like agent-screen: the new window briefly appears where Safari opens
  windows before it is moved (in the same AppleScript); while it exists it is
  Safari's front window, so a Dock click on Safari lands in it. Keep runs short.
- New displays briefly make `loginwindow` read as the frontmost app; front-app
  reads wait that out (up to 3 s).
- arm64 only by default; the x86_64 slice is built but untested.

## License

MIT, see `LICENSE`. The private-API declarations adapt DeskPad's (MIT), see
`THIRD_PARTY_NOTICES.md`.
