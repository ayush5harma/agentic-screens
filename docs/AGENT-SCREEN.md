# For agent-screen users

`agent-screen` was the author's earlier, unpublished wrapper around
BetterDisplay. agentic-screens replaces it. If you never used it, you can
ignore this page.

`scripts/agent-screen` is a shim with agent-screen's command line, `status`
lines and selftest exit codes. `down` prints nothing on stdout through it. To
switch existing callers over, put it on `PATH` ahead of the BetterDisplay
version; nothing installs it over that. It finds the binary at
`$AGENTIC_SCREENS_BIN`, then on `PATH`, then in `/Applications`,
`~/Applications` and this repository's `dist/`.

## Comparison

The "Checked by" column is as recorded by the author on macOS 27.3.

| Feature | agent-screen + BetterDisplay | agentic-screens | Checked by |
|---|---|---|---|
| A visible, unthrottled screen per session | BetterDisplay virtual screen | `CGVirtualDisplay` owned by the session's helper | selftest |
| Up to 4, side by side right of the main display | yes, exit 4 beyond | same placement, exit 4 | selftest (two sessions); by hand (a fifth `up`) |
| 1920x1080, HiDPI off | yes | yes | selftest |
| `up` output lines | `session= window_id= tab_id= url=` | identical | selftest, shim |
| Tab id from the Safari bridge hub | yes | yes; optional, no wait when nothing listens | selftest |
| Focus kept on `up` | yes | yes | selftest |
| Session rules, exit 2, 3, 4, 5 | yes | same | unit tests, shim, selftest; exit 3 by code path only |
| need, wait-owner, resume | yes | yes, plus a `waiting` flag | selftest |
| attach, detach | main display, focus restored | main display or `AGENTIC_SCREENS_OWNER_DISPLAY`, focus restored | selftest on a stand-in display |
| Picture-in-picture | BetterDisplay Pro feature | built in | selftest |
| Click in the picture-in-picture | Cmd+click | Cmd+click forwards one click | selftest |
| Keys, drags and scroll in the picture-in-picture | not available | input mode, by double-click | selftest (click and key); unit tests (blocked shortcuts) |
| Recording and timeline | none | `.mp4`, `.json`, `.md` | selftest |
| Backend crashes | screen stays connected | the display goes with the helper | SIGTERM by hand; crash and SIGKILL not exercised |
| Selftest | exit 10 to 17 | exit 11 to 16; 10 and 17 cannot happen | run by hand |
| `status` output | screen, window, url, age, peek, attached, needed | the same lines; without the shim, also helper, input mode, recording and waiting | by hand |
