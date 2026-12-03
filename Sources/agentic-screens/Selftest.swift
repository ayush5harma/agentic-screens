import AgenticScreensCore
import ApplicationServices
import AVFoundation
import CoreGraphics
import Foundation

/// The whole dedicated-run path on this Mac, without touching the owner's
/// display: a stand-in "owner" virtual display takes the PiP and the attach,
/// a local test page counts timer ticks, animation frames, clicks and keys,
/// and every window and display the run makes is closed on every exit path.
/// One `ok|FAIL|SKIP <check>` line each; exit 1 on any FAIL.
final class Selftest {
    let record: Bool
    private var fails = 0
    private var oks = 0
    private var skips = 0
    private let tmp: URL
    private let pageURL: URL
    private var standinPID: pid_t?
    private var standinDir: URL?
    private var sessions: [String] = []
    private var env: [String: String] = ProcessInfo.processInfo.environment
    /// A state root of its own: the selftest never sees, clears or counts
    /// another agent's sessions.
    private let store: StateStore
    private var failures: [SelftestVerdict.Failure] = []
    private let tag = "selftest-\(getpid())"
    private var cleaned = false
    private var signalSources: [DispatchSourceSignal] = []

    init(record: Bool) {
        self.record = record
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("agentic-screens-\(getpid())", isDirectory: true)
        pageURL = tmp.appendingPathComponent("page.html")
        store = StateStore(root: tmp.appendingPathComponent("state", isDirectory: true))
    }

    // MARK: reporting

    private func ok(_ check: String) {
        oks += 1
        out("ok \(check)")
    }

    private func failed(_ check: String, _ detail: String = "", _ kind: SelftestVerdict.Failure = .other) {
        fails += 1
        failures.append(kind)
        out("FAIL \(check)\(detail.isEmpty ? "" : ": \(detail)")")
    }

    private func skip(_ check: String, _ why: String) {
        skips += 1
        out("SKIP \(check): \(why)")
    }

    private func check(_ cond: Bool, _ check: String, _ detail: @autoclosure () -> String = "", _ kind: SelftestVerdict.Failure = .other) {
        cond ? ok(check) : failed(check, detail(), kind)
    }

    // MARK: running

    func run() -> Int32 {
        installSignalCleanup()
        defer { cleanup() }
        do {
            try body()
        } catch let e as Exit {
            if e.code == .unavailable { failures.insert(.unavailable, at: 0) }
            if e.code == .busy { failures.insert(.busy, at: 0) }
            failed("selftest stopped early", "exit \(e.code.rawValue)")
        } catch {
            failed("selftest stopped early", "\(error)")
        }
        cleanup()
        let code = SelftestVerdict.exitCode(failures: failures)
        out("  recordings and helper logs of this run: \(tmp.path)")
        out("selftest: \(oks) ok, \(fails) FAIL, \(skips) SKIP (exit \(code))")
        record(code)
        return code
    }

    /// agent-screen's verdict file, beside the state root, for `pending`:
    /// "epoch<TAB>code<TAB>reason". A busy run says nothing about the Mac.
    private func record(_ code: Int32) {
        guard SelftestVerdict.recorded(code: code) else { return }
        let file = Env.stateRoot.deletingLastPathComponent().appendingPathComponent(Env.stateRoot.lastPathComponent + "-selftest.tsv")
        let reason = code == 0 ? "ok" : "\(fails) check(s) failed"
        try? FileMoves.writeIntoPlace(Data("\(now())\t\(code)\t\(reason)\n".utf8), to: file)
    }

    private func body() throws {
        guard VirtualScreen.isAvailable else {
            failed("virtual displays available", "CGVirtualDisplay is missing on this macOS")
            throw Exit(code: .unavailable)
        }
        ok("virtual displays available (CGVirtualDisplay)")
        guard Safari.isRunning else {
            failed("Safari running", "open Safari and run the selftest again")
            throw Exit(code: .failed)
        }
        switch Safari.automationProbe() {
        case .success: ok("Safari automation allowed")
        case .failure(let e):
            failed("Safari automation allowed", e.message.contains("-1743")
                   ? "denied (-1743): System Settings > Privacy & Security > Automation, allow this terminal to control Safari" : e.message,
                   e.message.contains("-1743") ? .automation : .other)
            throw Exit(code: .failed)
        }

        let frontBefore = Safari.stableFrontApp()
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try Self.page.write(to: pageURL, atomically: true, encoding: .utf8)
        let recordings = tmp.appendingPathComponent("recordings", isDirectory: true)
        env["AGENTIC_SCREENS_RECORDINGS_DIR"] = recordings.path
        env["AGENTIC_SCREENS_NOTIFY"] = "0"
        env["AGENTIC_SCREENS_POLL"] = "0.25"
        env["AGENTIC_SCREENS_STATE_DIR"] = store.root.path
        env["AGENTIC_SCREENS_SELFTEST"] = "1"
        // The page carries a query the timeline must not keep.
        let pageWithQuery = pageURL.absoluteString + "?token=SELFTEST-SECRET"
        env.removeValue(forKey: "AGENTIC_SCREENS_SESSION")
        env.removeValue(forKey: "AGENT_SCREEN_SESSION")
        if !record { env["AGENTIC_SCREENS_RECORD"] = "0" }

        // The stand-in owner display: the PiP and attach go there, never to
        // the owner's real display.
        let owner = try startStandin()
        env["AGENTIC_SCREENS_OWNER_DISPLAY"] = String(owner.id)


        // Session A.
        let a = "\(tag)-a"
        let upA = cli(["--session", a, "up", pageWithQuery], timeout: 90)
        guard upA.ok else {
            failed("up opened the agent window", "exit \(upA.status): \(upA.stderr.split(separator: "\n").last ?? "")",
                   upA.status == ExitCode.busy.rawValue ? .busy : (upA.stderr.contains("did not come up") ? .screen : .other))
            throw Exit(code: .failed)
        }
        sessions.append(a)
        let lines = Self.keyValues(upA.stdout)
        check(lines["session"] == a && lines["window_id"].flatMap(Int.init) != nil && lines["tab_id"] != nil && lines["url"] == pageWithQuery,
              "up printed session=, window_id=, tab_id=, url=", upA.stdout)
        guard let wid = lines["window_id"].flatMap(Int.init), let hA = helper(a), let screenA = hA.bounds?.cgRect, let displayA = hA.displayID else {
            failed("agent screen came up", "no helper status", .screen)
            throw Exit(code: .failed)
        }
        let stA = try store.load(a)
        check(VirtualScreen.onlineDisplays().contains(displayA), "agent screen appeared in CGGetOnlineDisplayList (\(stA.screen), display \(displayA))", "", .screen)
        let boundsA = Safari.bounds(wid)
        check(boundsA.map { PiPGeometry.isCentred($0, in: screenA) && screenA.contains($0) } ?? false,
              "window bounds lie on the agent screen", "window \(boundsA.map(CLI.describe) ?? "?") screen \(CLI.describe(screenA))")
        let frontAfterUp = Safari.stableFrontApp()
        check(frontAfterUp == frontBefore, "frontmost app unchanged by up (\(frontBefore ?? "?"))", "now \(frontAfterUp ?? "?")")
        // The bridge is optional: only a hub that answers yet does not list
        // the tab is a failure (exit 13, as agent-screen's selftest).
        // A tab id `up` already printed needs no second question: asking again
        // could find the hub busy and report a skip for a step that passed.
        let tabID = lines["tab_id"] ?? ""
        if !tabID.isEmpty {
            check(true, "the Safari bridge listed the tab (\(tabID))", "")
        } else if !Hub.enabled {
            skip("the Safari bridge listed the tab", "AGENTIC_SCREENS_HUB=off")
        } else if Hub.query().reply != .answered {
            skip("the Safari bridge listed the tab", "the bridge is optional and is not answering")
        } else {
            check(false, "the Safari bridge listed the tab",
                  "the hub answers but tab_id is empty: check that the claude-for-safari extension is enabled in Safari", .bridgeTab)
        }

        // Visibility: the page is drawn and not throttled.
        if let s0 = pageState(wid) {
            usleep(5_000_000)
            if let s1 = pageState(wid) {
                let ticks = s1.ticks - s0.ticks, frames = s1.frames - s0.frames
                check(s1.visibility == "visible", "page visibilityState is visible", s1.visibility, .pageNotVisible)
                check(ticks >= 40, "page timer not throttled (\(ticks) ticks of a 100 ms timer in 5 s)", "\(ticks) < 40", .pageNotVisible)
                check(frames >= 200, "page animation not throttled (\(frames) rAF frames in 5 s)", "\(frames) < 200", .pageNotVisible)
            } else { failed("page counters readable", "", .pageNotVisible) }
        } else { failed("page counters readable", "neither do JavaScript nor the tab title answered", .pageNotVisible) }

        try pipChecks(session: a, wid: wid, screen: screenA, owner: owner)
        attachChecks(session: a, wid: wid, screen: screenA, owner: owner, frontBefore: frontBefore)
        ownerChecks(session: a)

        // Session B, concurrently.
        let b = "\(tag)-b"
        let upB = cli(["--session", b, "up", pageURL.absoluteString], timeout: 90)
        if upB.ok { sessions.append(b) }
        let stB = try? store.load(b)
        let hB = helper(b)
        check(stA.screen == "Agent Screen 1" && stB?.screen == "Agent Screen 2",
              "two concurrent sessions got Agent Screen 1 and Agent Screen 2", "got \(stA.screen) and \(stB?.screen ?? "none") (\(upB.stderr))")
        if let sB = hB?.bounds?.cgRect {
            check(!sB.intersects(screenA), "the two agent screens do not overlap", "\(CLI.describe(screenA)) vs \(CLI.describe(sB))")
        }

        // down, both.
        var videos: [String] = []
        var timelines: [String] = []
        var downErrors: [String: String] = [:]
        for s in [b, a] where sessions.contains(s) {
            let d = cli(["--session", s, "down"], timeout: 120)
            downErrors[s] = d.stderr
            let kv = Self.keyValues(d.stdout)
            if let v = kv["recording"] { videos.append(v) }
            if let t = kv["timeline"] { timelines.append(t) }
            check(d.ok, "down \(s)", d.stderr)
            sessions.removeAll { $0 == s }
        }
        let online = VirtualScreen.onlineDisplays()
        let gone = [displayA, hB?.displayID].compactMap { $0 }.allSatisfy { !online.contains($0) }
        check(gone, "down removed the agent screens from CGGetOnlineDisplayList", "online: \(online)")
        check(Safari.windowAlive(wid) == false, "down closed the agent window")

        if !record {
            skip("recording finalized", "--no-record / AGENTIC_SCREENS_RECORD=0")
        } else if hA.screenCapture == false {
            skip("recording finalized", "needs Screen Recording for \(Env.grantee) (System Settings > Privacy & Security > Screen & System Audio Recording)")
        } else {
            let mine = videos.first { $0.contains("_\(a)_") }
            if let mine, let (duration, tracks) = Self.movieInfo(mine) {
                check(duration > 0 && tracks >= 1 && mine.hasPrefix(recordings.path),
                      "recording is a playable mp4 in the recordings dir (\(String(format: "%.1f", duration)) s, \(tracks) video track)", mine)
            } else {
                failed("recording is a playable mp4 in the recordings dir", mine ?? "down printed no recording= (\(downErrors[a] ?? ""))")
            }
            let md = timelines.first { $0.contains("_\(a)_") }
            let json = md.map { URL(fileURLWithPath: $0).deletingPathExtension().appendingPathExtension("json").path }
            let text = md.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
            check(json.map { FileManager.default.fileExists(atPath: $0) } == true && text.contains("| need |") && text.contains("| attach |"),
                  "timeline .md and .json written beside it, with need and attach", md ?? "none")
            check(text.contains("recording paused"), "attach paused the recording and the timeline marks the gap", md ?? "none")
            let jsonText = json.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
            check(!text.isEmpty && !text.contains("SELFTEST-SECRET") && !jsonText.contains("SELFTEST-SECRET"),
                  "the timeline drops the URL's query", "the query string is in the timeline")
        }

        stopStandin()
        check(!VirtualScreen.onlineDisplays().contains(owner.id), "stand-in owner display removed")
    }

    // MARK: PiP and input

    private func pipChecks(session s: String, wid: Int, screen: CGRect, owner: (id: CGDirectDisplayID, bounds: CGRect)) throws {
        let p = cli(["--session", s, "peek", "on"])
        check(p.ok, "peek on", p.stderr)
        var h = helper(s)
        for _ in 0..<40 where (h?.pipFrames ?? 0) < 3 || h?.pipImage == nil {
            usleep(100_000)
            h = helper(s)
        }
        guard let h, let image = h.pipImage?.cgRect, let pipWindow = h.pipWindowNumber else {
            failed("PiP window exists", "the helper reports none", .pipMissing)
            return
        }
        check(h.pip == true && owner.bounds.contains(image), "PiP window exists on the stand-in owner display",
              "image \(CLI.describe(image)) owner \(CLI.describe(owner.bounds))", .pipMissing)
        let main = CGDisplayBounds(CGMainDisplayID())
        check(!main.intersects(image), "nothing on the owner's real main display")
        if h.screenCapture == false {
            skip("PiP mirror is not blank", "needs Screen Recording for \(Env.grantee) (System Settings > Privacy & Security > Screen & System Audio Recording)")
        } else {
            check((h.pipFrames ?? 0) > 0 && (h.pipColours ?? 0) > 2,
                  "PiP mirror is not blank (\(h.pipFrames ?? 0) frames, \(h.pipColours ?? 0) colours in the helper's last frame)", h.error ?? "", .pipBlank)
            if let n = Self.captureColours(window: pipWindow) {
                check(n > 2, "PiP window capture is not blank (\(n) colours via screencapture -l)", "\(n) colours", .pipBlank)
            } else {
                skip("PiP window capture is not blank", "screencapture could not capture it (this terminal may lack Screen Recording)")
            }
        }

        guard h.accessibility == true, AXIsProcessTrusted() else {
            skip("PiP input forwarding", "needs Accessibility for \(Env.grantee) and for this terminal (System Settings > Privacy & Security > Accessibility)")
            return
        }
        guard let helperPID = h.pid else { return failed("helper pid known") }
        // Aim at the page: 50 % across, 60 % down the agent screen.
        let target = CGPoint(x: screen.minX + screen.width * 0.5, y: screen.minY + screen.height * 0.6)
        let onPiP = Self.map(target, from: screen, to: image)
        let cursorBefore = CGEvent(source: nil)?.location
        let frontBefore = Safari.stableFrontApp()
        let mainBefore = safariMainWindow()

        // Double-click on the PiP, posted to the helper itself.
        Self.click(at: onPiP, pid: helperPID, window: pipWindow, clicks: 1)
        usleep(80_000)
        Self.click(at: onPiP, pid: helperPID, window: pipWindow, clicks: 2)
        let afterDouble = helper(s) { $0.inputMode == true }
        check(afterDouble?.inputMode == true, "synthetic double-click on the PiP entered input mode",
              "input_mode \(afterDouble?.inputMode.map(String.init) ?? "?")")
        let mainDuring = safariMainWindow()

        let c0 = pageState(wid)?.clicks ?? -1
        Self.click(at: onPiP, pid: helperPID, window: pipWindow, clicks: 1)
        usleep(600_000)
        let st1 = pageState(wid)
        let c1 = st1?.clicks ?? -1
        check(c1 == c0 + 1, "a click on the PiP in input mode reached the page (clicks \(c0) -> \(c1))", "clicks \(c0) -> \(c1)")
        if let lc = st1?.lastClick { out("  measured: page saw the click at screen (\(lc[0]), \(lc[1])), client (\(lc[2]), \(lc[3])); aimed at global (\(Int(target.x)), \(Int(target.y)))") }

        // A typed key, posted to the helper (the PiP is key in input mode).
        let k0 = pageState(wid)?.keys ?? -1
        Self.key(code: 0, chars: "a", pid: helperPID)
        usleep(600_000)
        let k1 = pageState(wid)?.keys ?? -1
        let keyState = helper(s) { _ in true }
        check(k1 > k0, "a key typed into the PiP in input mode reached the page (keys \(k0) -> \(k1))",
              "keys \(k0) -> \(k1); PiP key window: \(keyState?.pipKey.map(String.init) ?? "?")")

        // Esc leaves.
        Self.key(code: 53, chars: "\u{1b}", pid: helperPID)
        let afterEsc = helper(s) { $0.inputMode == false && $0.pipKey == false }
        check(afterEsc?.inputMode == false, "Esc left input mode")
        check(afterEsc?.pipKey == false, "the PiP gave up the keyboard on leaving input mode", "pip_key \(afterEsc?.pipKey.map(String.init) ?? "?")")
        let mainAfter = safariMainWindow()

        // Cmd+click forwards exactly one click and stays out of input mode.
        let d0 = pageState(wid)?.clicks ?? -1
        Self.click(at: onPiP, pid: helperPID, window: pipWindow, clicks: 1, flags: .maskCommand)
        usleep(600_000)
        let d1 = pageState(wid)?.clicks ?? -1
        let afterCmd = helper(s)
        check(d1 == d0 + 1 && afterCmd?.inputMode == false, "Cmd+click on the PiP forwarded one click without input mode (clicks \(d0) -> \(d1))",
              "clicks \(d0) -> \(d1), input_mode \(afterCmd?.inputMode.map(String.init) ?? "?")")

        // What moved, measured.
        let cursorAfter = CGEvent(source: nil)?.location
        let frontAfter = Safari.stableFrontApp()
        check(cursorBefore == cursorAfter, "the owner's cursor did not move while input was forwarded (\(Self.point(cursorBefore)))",
              "\(Self.point(cursorBefore)) -> \(Self.point(cursorAfter))")
        check(frontBefore == frontAfter, "the frontmost app did not change while input was forwarded (\(frontBefore ?? "?"))", "now \(frontAfter ?? "?")")
        out("  measured: Safari's main window before input mode \(mainBefore.map(String.init) ?? "?"), during \(mainDuring.map(String.init) ?? "?") (agent window \(wid)), after \(mainAfter.map(String.init) ?? "?")")
        check(mainAfter == mainBefore || mainBefore == nil, "Safari's previous main window was given back after input mode",
              "before \(mainBefore.map(String.init) ?? "?") after \(mainAfter.map(String.init) ?? "?")")
    }

    private func attachChecks(session s: String, wid: Int, screen: CGRect, owner: (id: CGDirectDisplayID, bounds: CGRect), frontBefore: String?) {
        let a = cli(["--session", s, "attach"])
        let onOwner = Safari.bounds(wid)
        check(a.ok && (onOwner.map { PiPGeometry.isCentred($0, in: owner.bounds) } ?? false),
              "attach moved the window onto the stand-in display", "\(a.stderr) bounds \(onOwner.map(CLI.describe) ?? "?")")
        let frontAttached = Safari.frontApp()
        check(frontAttached == Safari.bundleID, "attach made Safari active", frontAttached ?? "?")
        let d = cli(["--session", s, "detach"])
        let back = Safari.bounds(wid)
        check(d.ok && (back.map { PiPGeometry.isCentred($0, in: screen) } ?? false),
              "detach moved the window back onto the agent screen", "\(d.stderr) bounds \(back.map(CLI.describe) ?? "?")")
        usleep(300_000)
        let frontDetached = Safari.stableFrontApp()
        check(frontDetached == frontBefore, "detach gave focus back to \(frontBefore ?? "?")", "now \(frontDetached ?? "?")")
        // The detach set `released`; clear it so the need round trip starts clean.
        _ = try? store.update(s) { $0.released = false }
    }

    private func ownerChecks(session s: String) {
        let n = cli(["--session", s, "need", "selftest: a round trip"])
        let st = try? store.load(s)
        check(n.ok && st?.needed == "selftest: a round trip" && st?.peek == true, "need recorded the ask and turned peek on", n.stderr)
        let w = cli(["--session", s, "wait-owner", "1"], timeout: 30)
        check(w.status == ExitCode.timedOut.rawValue, "wait-owner with nobody coming timed out with exit 5", "exit \(w.status)")
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: executablePath)
        waiter.arguments = ["--session", s, "wait-owner", "30"]
        waiter.environment = env
        waiter.standardOutput = FileHandle.nullDevice
        waiter.standardError = FileHandle.nullDevice
        do { try waiter.run() } catch { return failed("wait-owner started", "\(error)") }
        usleep(1_000_000)
        let waiting = (try? store.load(s))?.waiting == true
        let r = cli(["--session", s, "resume"])
        let deadline = Date().addingTimeInterval(10)
        while waiter.isRunning && Date() < deadline { usleep(100_000) }
        if waiter.isRunning { waiter.terminate() }
        waiter.waitUntilExit()
        let cleared = (try? store.load(s))?.needed == nil
        check(waiting && r.ok && waiter.terminationStatus == 0 && cleared,
              "need / wait-owner / resume round trip (wait-owner returned 0 after resume)",
              "waiting \(waiting), resume \(r.status), wait-owner \(waiter.terminationStatus), ask cleared \(cleared)")
        _ = cli(["--session", s, "peek", "off"])
    }

    // MARK: the stand-in display

    private func startStandin() throws -> (id: CGDirectDisplayID, bounds: CGRect) {
        let dir = tmp.appendingPathComponent("owner", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        standinDir = dir
        standinPID = try spawnDetached(executablePath, [
            "_helper", "--standin", "--session", "\(tag)-owner", "--screen", "Agentic Screens Owner (selftest)",
            "--state-dir", dir.path, "--record", "0",
        ], cwd: dir.path, log: dir.appendingPathComponent("helper.log").path, disclaim: false)
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if let r = ControlSocket.send(HelperRequest(.status), dir: dir, timeout: 2), let b = r.bounds?.cgRect, let id = r.displayID {
                check(VirtualScreen.onlineDisplays().contains(id), "stand-in owner display appeared (display \(id) at \(CLI.describe(b)))")
                usleep(500_000)
                return (id, b)
            }
            usleep(100_000)
        }
        failed("stand-in owner display appeared", (try? String(contentsOf: dir.appendingPathComponent("helper.log"), encoding: .utf8)) ?? "", .screen)
        throw Exit(code: .failed)
    }

    private func stopStandin() {
        guard let pid = standinPID, let dir = standinDir else { return }
        _ = ControlSocket.send(HelperRequest(.quit), dir: dir, timeout: 3)
        var status: Int32 = 0
        for _ in 0..<50 {
            if waitpid(pid, &status, WNOHANG) == pid { break }
            usleep(100_000)
        }
        if isAlive(pid) {
            kill(pid, SIGKILL)
            waitpid(pid, &status, 0)
        }
        standinPID = nil
        usleep(500_000)
    }

    // MARK: cleanup on every path

    private func cleanup() {
        guard !cleaned else { return }
        cleaned = true
        for s in sessions { _ = cli(["--session", s, "down"], timeout: 120) }
        sessions = []
        stopStandin()
        try? FileManager.default.removeItem(at: pageURL)
    }

    private func installSignalCleanup() {
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            src.setEventHandler { [weak self] in
                out("FAIL selftest interrupted (signal \(sig)); cleaning up")
                self?.cleanup()
                exit(130)
            }
            src.resume()
            signalSources.append(src)
        }
    }

    // MARK: helpers

    private func cli(_ args: [String], timeout: Double = 60) -> ProcessResult {
        runProcess(executablePath, args, timeout: timeout, env: env)
    }

    private func helper(_ s: String) -> HelperResponse? {
        ControlSocket.send(HelperRequest(.status), dir: store.directory(s), timeout: 3)
    }

    /// The helper's status once `until` holds, or the last one after 3 s
    /// (its snapshot refreshes every half second).
    private func helper(_ s: String, until: (HelperResponse) -> Bool) -> HelperResponse? {
        var r = helper(s)
        let deadline = Date().addingTimeInterval(3)
        while let cur = r, !until(cur), Date() < deadline {
            usleep(100_000)
            r = helper(s)
        }
        return r
    }

    struct PageState {
        var ticks = 0, frames = 0, clicks = 0, keys = 0
        var visibility = ""
        var lastClick: [Int]?
    }

    /// The page's counters through `do JavaScript`, or from its title when
    /// Safari does not allow JavaScript from Apple Events.
    private func pageState(_ wid: Int) -> PageState? {
        if let js = Safari.doJavaScript(wid, "JSON.stringify({s: window.__as, v: document.visibilityState})"),
           let obj = try? JSONSerialization.jsonObject(with: Data(js.utf8)) as? [String: Any],
           let s = obj["s"] as? [String: Any] {
            var p = PageState()
            p.ticks = s["ticks"] as? Int ?? 0
            p.frames = s["frames"] as? Int ?? 0
            p.clicks = s["clicks"] as? Int ?? 0
            p.keys = s["keys"] as? Int ?? 0
            p.visibility = obj["v"] as? String ?? ""
            p.lastClick = (s["lastClick"] as? [Any])?.prefix(4).compactMap { ($0 as? NSNumber)?.intValue }
            return p
        }
        guard let title = Safari.tabTitle(wid), title.hasPrefix("AS ") else { return nil }
        var p = PageState()
        for part in title.split(separator: " ") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "t": p.ticks = Int(kv[1]) ?? 0
            case "r": p.frames = Int(kv[1]) ?? 0
            case "c": p.clicks = Int(kv[1]) ?? 0
            case "k": p.keys = Int(kv[1]) ?? 0
            case "v": p.visibility = kv[1]
            default: break
            }
        }
        return p
    }

    private func safariMainWindow() -> CGWindowID? {
        guard let pid = Safari.pid else { return nil }
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXMainWindowAttribute as CFString, &v) == .success,
              let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return InputForwarder.windowNumber(v as! AXUIElement)
    }

    static func keyValues(_ text: String) -> [String: String] {
        var d: [String: String] = [:]
        for line in text.split(separator: "\n") {
            if let eq = line.firstIndex(of: "=") { d[String(line[..<eq])] = String(line[line.index(after: eq)...]) }
        }
        return d
    }

    static func map(_ p: CGPoint, from a: CGRect, to b: CGRect) -> CGPoint {
        CGPoint(x: b.minX + (p.x - a.minX) / a.width * b.width, y: b.minY + (p.y - a.minY) / a.height * b.height)
    }

    static func point(_ p: CGPoint?) -> String { p.map { "\(Int($0.x)),\(Int($0.y))" } ?? "?" }

    private static let source = CGEventSource(stateID: .privateState)

    static func click(at p: CGPoint, pid: pid_t, window: Int, clicks: Int64, flags: CGEventFlags = []) {
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left) else { continue }
            e.setIntegerValueField(.mouseEventClickState, value: clicks)
            addressMouseEvent(e, to: CGWindowID(window), at: p)
            e.flags = flags
            e.postToPid(pid)
            usleep(30_000)
        }
    }

    static func key(code: CGKeyCode, chars: String, pid: pid_t) {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
            let u = Array(chars.utf16)
            e.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
            e.postToPid(pid)
            usleep(30_000)
        }
    }

    /// `screencapture -l` of one window, then agent-screen's distinct-colour
    /// count over a 32x24 grid.
    static func captureColours(window: Int) -> Int? {
        let png = FileManager.default.temporaryDirectory.appendingPathComponent("agentic-screens-pip-\(getpid()).png")
        defer { try? FileManager.default.removeItem(at: png) }
        guard runProcess("/usr/sbin/screencapture", ["-x", "-o", "-l", String(window), png.path], timeout: 15).ok,
              let src = CGImageSourceCreateWithURL(png as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = 64, h = 48
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var seen = Set<Int>()
        for gy in 0..<24 {
            for gx in 0..<32 {
                let o = ((gy * 2 + 1) * w + (gx * 2 + 1)) * 4
                seen.insert(Int(px[o] >> 4) << 8 | Int(px[o + 1] >> 4) << 4 | Int(px[o + 2] >> 4))
            }
        }
        return seen.count
    }

    /// (duration in seconds, video tracks), or nil when AVFoundation cannot open it.
    static func movieInfo(_ path: String) -> (Double, Int)? {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let sem = DispatchSemaphore(value: 0)
        var result: (Double, Int)?
        Task {
            if let d = try? await asset.load(.duration), let t = try? await asset.loadTracks(withMediaType: .video) {
                result = (d.seconds, t.count)
            }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 30)
        return result
    }

    /// Counts timer ticks, animation frames, clicks and keys; painted with a
    /// gradient so a working mirror is anything but one colour; mirrors the
    /// counters into the title for when JavaScript from Apple Events is off.
    static let page = """
    <!doctype html><html><head><meta charset="utf-8"><title>AS</title>
    <style>html{background:linear-gradient(90deg,#e22,#22e);height:100%}
    body{font:40px -apple-system,system-ui;color:#fff;margin:40px;height:100%}</style></head>
    <body><div>agentic-screens selftest page</div>
    <script>
    var st={ticks:0,frames:0,clicks:0,keys:0,lastClick:null};window.__as=st;
    function upd(){document.title='AS t='+st.ticks+' r='+st.frames+' c='+st.clicks+' k='+st.keys+' v='+document.visibilityState;}
    setInterval(function(){st.ticks++;upd();},100);
    (function f(){st.frames++;requestAnimationFrame(f);})();
    document.addEventListener('mousedown',function(e){st.clicks++;st.lastClick=[e.screenX,e.screenY,e.clientX,e.clientY];upd();},true);
    document.addEventListener('keydown',function(e){st.keys++;upd();},true);
    </script></body></html>
    """
}
