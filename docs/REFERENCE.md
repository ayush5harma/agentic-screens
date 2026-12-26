# Reference

## Command line

```
agentic-screens [--session <id>] [--no-record] <command>
```

`agentic-screens help` prints a summary.

| Command | What it does |
|---|---|
| `up <url>` | Take a free screen ("Agent Screen 1" to "4"), open `<url>` in a new Safari window on it and start recording. Prints `session=`, `window_id=`, `tab_id=` and `url=`. The URL must start with `http://`, `https://`, `file://` or `about:`, and Safari must be running. |
| `down` | Finish the recording, close the window, remove the screen. Prints `recording=` and `timeline=` when they exist. |
| `status` | Every session, or the named one: screen, window, url, age, peek, attached, what the agent is waiting for, helper and recording state. Read-only. |
| `peek [on\|off]` | Show (default) or hide the picture-in-picture. |
| `need "<what>"` | Turn the picture-in-picture on, post a notification and record what the agent is waiting for. |
| `wait-owner [seconds]` | Block (default 900) until `detach` or `resume`. |
| `attach` | Move the window to the owner's display and bring Safari to the front. |
| `detach` | Move the window back and reactivate the app that was frontmost. |
| `resume` | Release a `wait-owner` without attaching. |
| `selftest` | Run the whole path on a stand-in owner display. |

### Choosing a session

`--session <id>` wins, then `AGENTIC_SCREENS_SESSION`, then
`AGENT_SCREEN_SESSION`. A session id is a letter or digit followed by up to 63
letters, digits, `_` or `-`. `up` makes one up when none is given.

For the other commands, with no id: if there is one session, it is used. With
several, `attach` and `peek` take the single one waiting on the owner (`need`),
`detach` takes the single attached one, and anything else exits 2 and lists
them. `status` lists all of them.

`up --session <id>` with the id of an existing session exits 4 if that
session's helper answers and its window is still open. Otherwise it clears the
old session and starts a new one.

### Exit codes

| Code | Meaning |
|---|---|
| 0 | done |
| 1 | failed; the message says what was left behind |
| 2 | usage error, or several sessions and none named |
| 3 | virtual displays are not available on this macOS |
| 4 | all four screens are busy, or the session already has a window |
| 5 | `wait-owner` timed out |

`selftest` has its own codes, below.

## Settings

The helper process inherits the environment of the `up` that started it, so
set anything marked "helper" before `up`.

| Variable | Default | Meaning |
|---|---|---|
| `AGENTIC_SCREENS_SESSION` | | session id (`AGENT_SCREEN_SESSION` is also read) |
| `AGENTIC_SCREENS_RECORD` | on | `0` turns recording off, like `--no-record` |
| `AGENTIC_SCREENS_FPS` | 5 | recording frame rate, 1 to 60 |
| `AGENTIC_SCREENS_RECORDINGS_DIR` | `~/Movies/Agentic Screens` | where recordings go (see below) |
| `AGENTIC_SCREENS_RECORD_ATTACHED` | off | helper: `1` records the agent window while the owner holds it |
| `AGENTIC_SCREENS_RESPONSIBLE` | `caller` | `self` puts the Screen Recording and Accessibility grants on AgenticScreens.app |
| `AGENTIC_SCREENS_OWNER_DISPLAY` | main display | `CGDirectDisplayID` used by the picture-in-picture and `attach` |
| `AGENTIC_SCREENS_NOTIFY` | on | `0` stops `need` posting a notification |
| `AGENTIC_SCREENS_FALLBACK_FRONT` | `com.apple.Terminal` | app activated after `detach` when the one noted at `attach` was Safari, the login window or unknown |
| `AGENTIC_SCREENS_HUB` | `http://127.0.0.1:29170` | claude-for-safari bridge hub; `off` disables the lookup |
| `AGENTIC_SCREENS_STATE_DIR` | `~/.local/state/agentic-screens` | state root |
| `AGENTIC_SCREENS_TAB_WAIT` | 15 | seconds to wait for the bridge to list the new tab |
| `AGENTIC_SCREENS_LOCK_WAIT` | 60 | seconds `up` waits for another `up` |
| `AGENTIC_SCREENS_HELPER_WAIT` | 15 | seconds `up` waits for the screen to appear |
| `AGENTIC_SCREENS_POLL` | 2 | `wait-owner` polling interval, seconds |
| `AGENTIC_SCREENS_FINALIZE_WAIT` | 120 | seconds to wait for the movie to be written |
| `AGENTIC_SCREENS_DEBUG_EVENTS` | off | helper: `1` logs every event it receives, including forwarded key codes |

Build settings for `scripts/build-app.sh`:

| Variable | Default | Meaning |
|---|---|---|
| `AGENTIC_SCREENS_CODESIGN_IDENTITY` | `-` (ad-hoc) | signing identity |
| `AGENTIC_SCREENS_UNIVERSAL` | off | `1` builds arm64 and x86_64; fails with Xcode 16.0 |
| `AGENTIC_SCREENS_DIST` | `./dist` | output directory |

## Screens

Each session gets one 1920x1080 display with HiDPI off. Screen k is placed at
`x = main display width + (k-1) * 1920`, `y = 0`. macOS may adjust the
position; the tool uses wherever the display ends up.

## Recordings

The helper records its virtual display with ScreenCaptureKit into H.264 at 5
frames per second, with a target of 1.5 Mbit/s. Frames are written only when
the screen changes.

The destination is the first of these that is set:

1. `AGENTIC_SCREENS_RECORDINGS_DIR`
2. `SC_AGENT_RECORDINGS_DIR`
3. `$SC_ARTIFACTS_DIR/Agent Screen Recordings`, with `SC_ARTIFACTS_DIR` from
   the environment or from `/etc/system-config/paths.env` (`KEY=VALUE` lines)
4. `~/Movies/Agentic Screens`

The `SC_` variables and `paths.env` belong to the author's machine
configuration; you can ignore them.

Files are named `YYYY-MM-DD_HHMM_<session>_<host>.mp4`, with `.json` and `.md`
timelines of the same name. A taken movie name gets `-2`, `-3` and so on. The
movie is written in the session's state directory and moved into place at
`down` (through a hidden `.part` file when the destination is on another
volume), so a synced folder does not upload half a file. With recording turned
off (`--no-record` or `AGENTIC_SCREENS_RECORD=0`) there is no timeline either.

The timeline has the session id, the redacted URL (scheme, host, port and
path), start and end times, and each event with its offset into the video:
`up`, `peek on`, `peek off`, `need` (with its text), `attach`, `detach`,
`resume`, `released`, `wait-owner timed out`, `input mode on`,
`input mode off`, `cmd-click` and `down`.

While the owner holds the window, the video is black and the timeline says why.
With `AGENTIC_SCREENS_RECORD_ATTACHED=1` the agent window is recorded instead,
never the rest of the owner's display. Input forwarded through the
picture-in-picture happens on the agent screen and is recorded.

## Picture-in-picture

A floating, resizable 16:9 mirror at the bottom right of the owner's display.
Opening it does not activate anything.

- Double-click: input mode (orange border). Clicks, drags, scrolls and typed
  keys go to the agent window. Esc or another double-click leaves it. It also
  ends when the panel loses the keyboard.
- Cmd+click: forwards one click without entering input mode.

Events are posted to Safari's process with `CGEvent.postToPid`, so your mouse
cursor does not move and the frontmost app does not change. The panel does take
the keyboard while input mode is on.

Input mode starts only if the agent window can be made Safari's main window,
and each key press is sent only while it still is. Command+Q, W, N, T, M and H
(with or without other modifiers) are not forwarded, matched by their position
on the US layout.

WebKit drops a plain click sent to Safari while Safari is not the active app,
so forwarded clicks and drags carry Command then. The page sees `metaKey`, and
a link opens in a new background tab. Buttons, form fields, checkboxes and
canvases behave normally. To follow a link in place, use `attach`.

## Selftest

`agentic-screens selftest` needs Safari running. It creates a stand-in owner
display for the picture-in-picture and `attach`, opens a local page that counts
timer ticks, animation frames, clicks and keys, and records into a temporary
directory. It checks placement on the agent screen, that the page is visible
and not throttled, the picture-in-picture, input forwarding, `attach` and
`detach`, `need` with `wait-owner` and `resume`, two concurrent sessions, and
`down`.

It prints one `ok`, `FAIL` or `SKIP` line per check and a summary. A missing
grant gives `SKIP` lines naming it. Input forwarding needs Accessibility for
both the helper and the terminal. The bridge check is skipped when the bridge
is not answering or is turned off.

It uses its own state root and display product ids, so it does not touch other
sessions. The page is read with `do JavaScript` when Safari allows JavaScript
from Apple Events, and from the tab title otherwise.

The exit code is that of the first failure: 0 ok, 1 other, 3 virtual displays
unavailable, 4 busy, 11 screen never appeared, 12 Safari automation denied,
13 the bridge answered but did not list the tab, 14 page not visible or
throttled, 15 picture-in-picture blank, 16 picture-in-picture not found. The
result is written as `epoch<TAB>code<TAB>reason` to
`~/.local/state/agentic-screens-selftest.tsv`, except for a busy run.
