import AgenticScreensCore
import AppKit

let helpText = """
agentic-screens: a dedicated Safari window for one agent run, on a virtual
display of its own that the owner never looks at, recorded for later review,
torn down when the run ends.

Usage: agentic-screens [--session <id>] [--no-record] <command>
       (or AGENTIC_SCREENS_SESSION / AGENT_SCREEN_SESSION)
  up <url>            take a free screen ("Agent Screen 1".."4"), open <url> in
                      a new Safari window on it, start recording; prints
                      session=, window_id=, tab_id= (the optional claude-for-safari
                      bridge's id, empty without it; AGENTIC_SCREENS_HUB=off
                      skips the lookup) and url=
  peek [on|off]       a floating picture-in-picture of the screen on the
                      owner's display; double-click it for input mode (clicks,
                      scrolls and keys go to the agent window; Esc or another
                      double-click leaves), Cmd+click forwards one click
  down                finish the recording, close the window, release the
                      screen; prints recording= and timeline=
  status              every session (or the named one): screen, window, url,
                      age, peek, attached, what the agent is waiting for
  need "<what>"       the agent asks the owner: peek on, a notification
  wait-owner [secs]   block (default 900) until the owner detached or resumed
  attach / detach     the owner takes the window onto their display / gives
                      it back (the previously frontmost app is reactivated)
  resume              release a wait-owner without attaching
  selftest            the whole path on a stand-in owner display; one
                      ok|FAIL|SKIP line per check

Exit: 0 done; 1 failed; 2 usage (or several sessions and none named);
3 virtual displays unavailable; 4 all four screens busy, or the session already
has a window; 5 wait-owner timed out.

Recordings: AGENTIC_SCREENS_RECORDINGS_DIR, default ~/Movies/Agentic Screens.
(SC_AGENT_RECORDINGS_DIR and SC_ARTIFACTS_DIR are read too, for the author's own
machine configuration; ignore them.) AGENTIC_SCREENS_FPS (5),
AGENTIC_SCREENS_RECORD=0 or --no-record to turn it off.
"""

func runMain() -> Int32 {
    var args = Array(CommandLine.arguments.dropFirst())
    if args.first == "_watch" { Watcher.run(Array(args.dropFirst())) }
    if args.first == "_helper" {
        guard let config = HelperConfig.parse(Array(args.dropFirst())) else {
            say("bad helper arguments: \(args)")
            return ExitCode.usage.rawValue
        }
        HelperApp.run(config)
    }

    var session = Env.session
    var record = Env.recordDefault
    var rest: [String] = []
    while !args.isEmpty {
        let a = args.removeFirst()
        switch a {
        case "--session":
            guard !args.isEmpty else { return usageExit().code.rawValue }
            session = args.removeFirst()
        case _ where a.hasPrefix("--session="):
            session = String(a.dropFirst("--session=".count))
        case "--no-record":
            record = false
        default:
            rest.append(a)
        }
    }
    let cli = CLI(session: session, record: record)
    let command = rest.first ?? ""
    let operands = Array(rest.dropFirst())
    do {
        switch command {
        case "up": try cli.up(operands.first)
        case "down": try cli.down()
        case "status": try cli.status()
        case "peek": try cli.peek(operands.first)
        case "need": try cli.need(operands)
        case "wait-owner": try cli.waitOwner(operands.first)
        case "attach": try cli.attach()
        case "detach": try cli.detach()
        case "resume": try cli.resume()
        case "selftest": return Selftest(record: record).run()
        case "-h", "--help", "help": print(helpText)
        default:
            return usageExit().code.rawValue
        }
    } catch let e as Exit {
        return e.code.rawValue
    } catch {
        say("\(error)")
        return ExitCode.failed.rawValue
    }
    return ExitCode.ok.rawValue
}

exit(runMain())
