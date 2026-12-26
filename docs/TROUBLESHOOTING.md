# Troubleshooting

Start with `agentic-screens status` and `agentic-screens selftest`. A running
session logs to `~/.local/state/agentic-screens/<session>/helper.log`; after
`down` the log is in `~/.local/state/agentic-screens/logs/<session>.log`.

| Message or symptom | What to do |
|---|---|
| `Safari is not running; start it first` | Open Safari and run `up` again. |
| Error `-1743` from Safari | Allow your terminal to control Safari in System Settings > Privacy & Security > Automation. |
| `did not come up within 15s` | Read the helper log. `AGENTIC_SCREENS_HELPER_WAIT` raises the limit. |
| Exit 3, `unavailable` | This macOS lacks `CGVirtualDisplay`. There is no workaround in this tool. |
| Exit 4, `busy` | Four screens are in use, or the session already has a window. See `status`, then `down` a session. |
| `recording is off for this session` | Add Screen Recording for the terminal app (or AgenticScreens.app with `AGENTIC_SCREENS_RESPONSIBLE=self`), then start a new session. macOS may require you to quit and reopen the app first. |
| The picture-in-picture is black | Same grant. |
| `input needs Accessibility` | Add the same app under Accessibility. |
| Grants stop working after a rebuild | An ad-hoc signature changes with every build. Set `AGENTIC_SCREENS_CODESIGN_IDENTITY`, or grant again. |
| `tab_id=` is empty | Expected without the claude-for-safari bridge. With it, check that the extension is enabled and the hub is running. `AGENTIC_SCREENS_HUB=off` stops the lookup. |
| A link clicked in the picture-in-picture opens a new tab | Expected while Safari is in the background. Use `attach`. |
| `agent window ... is gone` or `Safari restarted since up` | Run `agentic-screens --session <id> down`. A window from before a Safari restart is left untouched. |
| `Safari would not close window` | The screen is kept so the window stays off your display. Run `down` again. |
| `kept N recording file(s) that could not be moved into place` | The files are in `~/.local/state/agentic-screens/orphans/`. Check that the recordings folder is writable. |
| A recording name ends in `-incomplete` | The helper died mid-session; the movie runs up to its last written fragment. |
