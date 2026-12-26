# agentic-screens

A macOS command-line tool that gives an AI agent's Safari window a virtual
display of its own, records the session, and lets you watch or step in through
a picture-in-picture.

## Why

A page you cannot see (a background tab, a covered window, another Space) is
`hidden` to Safari, which throttles its timers and animation frames. Live
device streams and video stall. A window on a screen nobody looks at is still
drawn, so this tool creates such a screen (with CoreGraphics' private
`CGVirtualDisplay` API) and puts the agent's window there, leaving your own
screen alone.

It creates and manages the window; it does not drive the page. Drive it with
AppleScript using the printed `window_id`, or with `tab_id` and the optional
[claude-for-safari](https://github.com/ayush5harma/claude-for-safari) bridge.

## Requirements

- macOS 14 or later. It has been used end to end on macOS 27 with Safari 27
  only.
- Swift 6, from Xcode or the Command Line Tools.
- Safari, already running when you call `up`.
- Apple silicon. `AGENTIC_SCREENS_UNIVERSAL=1` also builds x86_64 (not with
  Xcode 16.0); that slice has not been run on an Intel Mac.

### Privacy grants

| Grant | Needed for | Without it |
|---|---|---|
| Automation: control Safari | opening, moving and closing the window | `up` fails |
| Screen & System Audio Recording | the recording and the picture-in-picture | no video; the picture-in-picture stays black |
| Accessibility | typing and clicking through the picture-in-picture; closing the window if the helper is terminated | input is refused with a message |

The tool never prompts for Screen Recording or Accessibility: add them in
System Settings > Privacy & Security. By default they belong to the terminal
app that runs the command. With `AGENTIC_SCREENS_RESPONSIBLE=self` they belong
to AgenticScreens.app instead; sign it with a stable identity, or you must
grant them again after every rebuild.

## Install

```sh
git clone https://github.com/ayush5harma/agentic-screens.git
cd agentic-screens
scripts/build-app.sh          # -> dist/AgenticScreens.app, ad-hoc signed
cp -R dist/AgenticScreens.app /Applications/
mkdir -p ~/.local/bin         # must be on your PATH
ln -sf /Applications/AgenticScreens.app/Contents/MacOS/agentic-screens ~/.local/bin/agentic-screens
agentic-screens selftest
```

To sign with your own identity, set `AGENTIC_SCREENS_CODESIGN_IDENTITY` when
building. To update, end all sessions, delete the old app and repeat.

`selftest` creates temporary virtual displays, opens Safari windows on them and
removes both. It prints one `ok`, `FAIL` or `SKIP` line per check; a missing
grant gives a `SKIP` naming it.

## Use

```sh
agentic-screens --session demo up https://example.com
# prints session=demo, window_id=, tab_id= (empty without the bridge), url=
agentic-screens --session demo peek on                       # watch it
agentic-screens --session demo need "sign in to the dashboard"
agentic-screens --session demo wait-owner 600                # agent waits
agentic-screens --session demo down                          # prints recording= and timeline=
```

After `need`, you run `agentic-screens attach` (the window comes to your
display), do the task and run `agentic-screens detach`; `wait-owner` returns.

| Command | What it does |
|---|---|
| `up <url>` | take a free screen, open `<url>` in a new Safari window on it, start recording |
| `down` | finish the recording, close the window, remove the screen |
| `status` | list sessions, or show one |
| `peek [on\|off]` | show or hide the picture-in-picture |
| `need "<what>"` | ask the owner: picture-in-picture on, plus a notification |
| `wait-owner [seconds]` | block until `detach` or `resume` (default 900) |
| `attach` / `detach` | move the window to your display / hand it back |
| `resume` | release `wait-owner` without attaching |
| `selftest` | check the whole path |

Up to four sessions run at once. In the picture-in-picture, double-click to
start input mode (clicks, scrolls and keys go to the agent window; Esc leaves),
or Cmd+click to forward a single click.

Common settings: `AGENTIC_SCREENS_SESSION` (instead of `--session`),
`--no-record`, `AGENTIC_SCREENS_RECORDINGS_DIR`, `AGENTIC_SCREENS_HUB=off` (no
bridge lookup). All settings and exit codes are in
[docs/REFERENCE.md](docs/REFERENCE.md).

## What is recorded

Every session is recorded from `up` to `down` unless you turn it off, into
`~/Movies/Agentic Screens` by default: an H.264 `.mp4` of the agent screen and
a `.json` and `.md` timeline.

- While you hold the window (`attach` until `detach`), recording pauses and the
  video shows black.
- **Anything you type through the picture-in-picture is recorded.** Use
  `attach` for passwords and one-time codes.
- The timeline drops credentials, query and fragment from the URL. The video
  shows whatever the page shows, the session's state file keeps the full URL,
  and the URL is visible in the process list while the session runs. Do not put
  secrets in it.

## Uninstall

End every session (`agentic-screens status`, then
`agentic-screens --session <id> down`), move anything you want out of
`~/.local/state/agentic-screens/orphans`, then:

```sh
rm ~/.local/bin/agentic-screens
rm -rf /Applications/AgenticScreens.app ~/.local/state/agentic-screens
rm -f ~/.local/state/agentic-screens-selftest.tsv
```

Remove the grants in System Settings > Privacy & Security. Recordings are left
where they are.

## Limits

- `CGVirtualDisplay`, and parts of input forwarding, are private API. A macOS
  update can break them.
- While Safari is in the background, forwarded clicks carry the Command key,
  so a link opens in a background tab instead of navigating.
- Command+Q, W, N, T, M and H are never forwarded. They are matched by US key
  position, so on other layouts (AZERTY, Dvorak) some may get through.
- A new window appears briefly where Safari opens windows before it is moved.
- If the helper process is killed, its window lands on your display for a
  moment before a watcher closes it.

The full list is in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#known-gaps).

## Documentation

- [Reference](docs/REFERENCE.md): commands, settings, exit codes, recordings,
  picture-in-picture, selftest
- [Architecture](docs/ARCHITECTURE.md): processes, state, recorder, known gaps
- [Troubleshooting](docs/TROUBLESHOOTING.md)
- [For agent-screen users](docs/AGENT-SCREEN.md): the compatibility shim for
  the author's earlier wrapper
- [Contributing](CONTRIBUTING.md), [security policy](SECURITY.md) and
  [code of conduct](CODE_OF_CONDUCT.md)

## License

MIT, see [LICENSE](LICENSE). The private-API declarations are adapted from
DeskPad (MIT), see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
