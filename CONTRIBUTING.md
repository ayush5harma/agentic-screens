# Contributing

Bug reports and pull requests are welcome. For a larger change, open an issue
first. Do not report a vulnerability in an issue; see [SECURITY.md](SECURITY.md).

## Build and test

You need macOS 14 or later and Swift 6 (Xcode or the Command Line Tools).

```sh
swift build
swift test                                  # unit tests, AgenticScreensCore only
scripts/build-app.sh                        # -> dist/AgenticScreens.app
dist/AgenticScreens.app/Contents/MacOS/agentic-screens selftest
```

`swift test` needs no window server, Safari or privacy grant. CI runs it, and
builds the app, on macOS runners.

CI does not run `selftest`: it needs a logged-in desktop, Safari and privacy
grants. Run it yourself for any change to the helper, the Safari control, the
recorder or the picture-in-picture. It creates virtual displays and opens
Safari windows while it runs.

The layout is described in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). Put
logic that does not need the window server in `AgenticScreensCore` and test it
there.

## What a pull request needs

- One change, with what was wrong or missing and why this fixes it.
- A passing `swift test`, and the `selftest` summary line when it applies, or a
  note that you did not run it.
- A test for new logic in `AgenticScreensCore`.
- Updated documentation when behaviour, a setting or an exit code changes, and
  an entry in [CHANGELOG.md](CHANGELOG.md) for a change users will notice.

## Things to keep

- Other scripts build the newest `main`: keep `scripts/build-app.sh`, the
  product name, the bundle identifier and the install paths stable.
- `scripts/agent-screen` callers depend on the output lines and exit codes.
- The tool moves, types into and closes only the Safari window it opened. A
  change must not widen that.

## Privacy

Do not put secrets or personal details in code, tests, commits or issues: no
real names, email addresses, host names, home directory paths or tokens.
Recordings, timelines and helper logs can contain all of these, so check them
before attaching one.
