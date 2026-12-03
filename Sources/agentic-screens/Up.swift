import AgenticScreensCore
import AppKit

/// Tears a half-made session down if `up` is interrupted (Ctrl-C in the
/// agent's shell, a SIGTERM from its harness), so no helper, display or
/// window is left behind.
final class UpInterruptGuard {
    private var sources: [DispatchSourceSignal] = []
    private let lock = NSLock()
    private var armedSession: String?

    func arm(_ cli: CLI, session: String) {
        lock.withLock { armedSession = session }
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            src.setEventHandler { [weak self] in
                guard let s = self?.lock.withLock({ self?.armedSession }) else { exit(130) }
                say("interrupted (signal \(sig)); tearing session \(s) down")
                cli.teardown(s)
                exit(130)
            }
            src.resume()
            sources.append(src)
        }
    }

    /// `up` finished: from here on the session is the agent's to `down`.
    func disarm() {
        lock.withLock { armedSession = nil }
        sources.forEach { $0.cancel() }
        for sig in [SIGINT, SIGTERM, SIGHUP] { signal(sig, SIG_DFL) }
    }
}

extension CLI {
    func up(_ url: String?) throws {
        guard let url, !url.isEmpty else { throw usageExit() }
        let schemes = ["http://", "https://", "file://", "about:"]
        guard schemes.contains(where: { url.lowercased().hasPrefix($0) }) else { throw fail("not a URL: \(url)", .usage) }
        guard VirtualScreen.isAvailable else {
            throw fail("unavailable: CoreGraphics' virtual displays (CGVirtualDisplay) are missing on this macOS; drive the page in a background Safari tab instead, which is hidden and throttled", .unavailable)
        }
        let s = session ?? "a\(now())-\(getpid())"
        guard SessionRules.isValidSessionID(s) else { throw fail("not a session id: \(s)", .usage) }
        guard Safari.isRunning else { throw fail("Safari is not running; start it first") }

        let lock = try RootLock(root: store.root, wait: Env.lockWait)
        defer { withExtendedLifetime(lock) {} }

        if let st = try? store.load(s) {
            if case .live = helperState(s, st), case .owned(let wid) = ownership(st) {
                throw fail("busy: session \(s) already has agent window \(wid) (\(st.url)); run \(progName) --session \(s) down first", .busy)
            }
            say("clearing stale session \(s)")
            guard teardown(s).closed else { throw fail("session \(s) could not be cleared; run \(progName) --session \(s) down", .busy) }
        }
        let used = clearStale(except: s)
        guard let slot = SessionRules.firstFreeSlot(used: Set(used.values)) else {
            throw fail("busy: \(SessionRules.maxScreens) agent screens in use (sessions: \(used.keys.sorted().joined(separator: " "))); wait for one to finish", .busy)
        }
        let name = SessionRules.screenName(slot: slot)
        var st = SessionState(session: s, slot: slot, screen: name, url: url, created: now())
        st.record = record
        try store.create(st)
        let guardian = UpInterruptGuard()
        guardian.arm(self, session: s)

        let recordings = Env.recordings
        let dir = store.directory(s)
        let pid: pid_t
        do {
            pid = try spawnDetached(executablePath, [
                "_helper", "--session", s, "--slot", String(slot), "--screen", name, "--url", url,
                "--record", record ? "1" : "0", "--fps", String(Env.fps),
                "--recordings-dir", recordings.directory.path, "--state-dir", dir.path,
            ], cwd: dir.path, log: dir.appendingPathComponent("helper.log").path, disclaim: Env.responsibleSelf)
        } catch {
            store.remove(s)
            throw fail("could not start the helper: \(error)")
        }
        let start = ProcessIdentity.startTime(pid)
        st = try store.update(s) { $0.helperPID = pid; $0.helperStart = start }

        // Ready: the screen is in NSScreen and the recorder has started (or
        // said why not). The helper is this process's child: reap it if it
        // dies, or it would look alive as a zombie.
        var ready: HelperResponse?
        let deadline = Date().addingTimeInterval(Env.helperWait)
        while Date() < deadline {
            if let r = helper(s, HelperRequest(.status), timeout: 3), r.bounds != nil { ready = r; break }
            ProcessIdentity.reap(pid)
            if ProcessIdentity.startTime(pid) == nil { break }
            usleep(100_000)
        }
        guard let ready, let screenBounds = ready.bounds?.cgRect else {
            let tail = (try? String(contentsOf: dir.appendingPathComponent("helper.log"), encoding: .utf8))?
                .split(separator: "\n").last.map(String.init) ?? "no log"
            teardown(s)
            throw fail("\"\(name)\" did not come up within \(Int(Env.helperWait))s (\(tail)); cleaned up")
        }
        st = try store.update(s) { $0.displayID = ready.displayID }
        if record, ready.recording != true {
            say("recording is off for this session: \(ready.recordingError ?? "the recorder did not start")")
        }

        let front = Safari.stableFrontApp()
        // Retried for up to the tab wait: a screen appearing makes the bridge
        // answer with errors for a few seconds (agent-screen measured it).
        // A refused connection (no bridge installed) ends the wait at once.
        var before: [Hub.Tab]?
        if Hub.enabled {
            let hubDeadline = Date().addingTimeInterval(Env.tabWait)
            repeat {
                let (reply, tabs) = Hub.query()
                if HubPolicy.step(reply, tabListed: true) == .done { before = tabs; break }
                if HubPolicy.step(reply, tabListed: true) == .giveUp { break }
                sleep(1)
            } while Date() < hubDeadline
        }

        let wid: Int
        switch Safari.openWindow(url: url, bounds: screenBounds) {
        case .success(let id): wid = id
        case .failure(let e):
            teardown(s)
            throw fail("Safari did not open the window (\(e)); released the screen")
        }
        // Recorded before anything else can fail, so `down` can always find it.
        st = try store.update(s) { $0.windowID = wid; $0.safariPID = Safari.pid }
        spawnWatcher(s, helper: pid, start: start)

        var got = Safari.bounds(wid)
        if got.map({ !PiPGeometry.isCentred($0, in: screenBounds) }) ?? true {
            Safari.setBounds(wid, screenBounds)
            got = Safari.bounds(wid)
        }
        guard let placed = got, PiPGeometry.isCentred(placed, in: screenBounds) else {
            let t = teardown(s)
            throw fail("window \(wid) did not move onto \"\(name)\" (bounds: \(got.map(Self.describe) ?? "none")); \(t.closed ? "closed it and released the screen" : "it would not close")")
        }

        // Hand focus back only if Safari took it: an owner who switched apps
        // meanwhile keeps the app they chose.
        if let front, front != Safari.bundleID, front != Safari.loginWindow, Safari.stableFrontApp() == Safari.bundleID {
            Safari.activate(bundleID: front)
            say("Safari took focus when the window opened; gave focus back to \(front)")
        }
        if front == Safari.bundleID {
            say("Safari was frontmost: its key window is now the agent window; keep the run short")
        }

        var tab = ""
        if let before {
            if let t = Hub.findTab(before: Set(before.map(\.windowID)), url: url, timeout: Env.tabWait) {
                tab = t
                st = try store.update(s) { $0.tabID = t }
            } else {
                say("the bridge did not list the new window's tab within \(Int(Env.tabWait))s; tab_id is empty")
            }
        } else {
            if Hub.enabled {
                say("the optional claude-for-safari bridge did not answer at \(Env.hub); tab_id is empty (set AGENTIC_SCREENS_HUB=off to stop looking)")
            }
        }
        if helper(s, HelperRequest(.window, windowID: wid, pid: Safari.pid))?.ok != true {
            say("the helper did not take the agent window; the PiP cannot forward input")
        }
        event(s, "up", "window \(wid), tab \(tab.isEmpty ? "-" : tab), \(name)")
        guardian.disarm()

        out("session=\(s)")
        out("window_id=\(wid)")
        out("tab_id=\(tab)")
        out("url=\(url)")
    }

    /// A small process that waits (kqueue NOTE_EXIT) for the helper to exit
    /// and, if the session was not torn down by `down`, closes the agent
    /// window by its exact id: a helper that crashed or was SIGKILLed would
    /// otherwise leave the window on the owner's display.
    private func spawnWatcher(_ s: String, helper pid: pid_t, start: UInt64?) {
        guard let start else { return }
        let dir = store.directory(s)
        do {
            let w = try spawnDetached(executablePath, ["_watch", "--state-dir", dir.path, "--pid", String(pid), "--start", String(start)],
                                      cwd: dir.path, log: dir.appendingPathComponent("helper.log").path, disclaim: false)
            ProcessIdentity.reap(w)
        } catch {
            say("could not start the window watcher: \(error)")
        }
    }
}

/// `_watch`: see `spawnWatcher`.
enum Watcher {
    static func run(_ args: [String]) -> Never {
        var dir: URL?, pid: pid_t?, start: UInt64?
        var i = 0
        while i + 1 < args.count {
            switch args[i] {
            case "--state-dir": dir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            case "--pid": pid = pid_t(args[i + 1])
            case "--start": start = UInt64(args[i + 1])
            default: break
            }
            i += 2
        }
        guard let dir, let pid, let start else { exit(2) }
        let src = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        src.setEventHandler { act(dir: dir) }
        src.resume()
        // The helper may already be gone.
        if !ProcessIdentity.isHelper(pid: pid, start: start) { act(dir: dir) }
        dispatchMain()
    }

    private static func act(dir: URL) -> Never {
        usleep(500_000)
        let store = StateStore(root: dir.deletingLastPathComponent())
        let s = dir.lastPathComponent
        if let st = try? store.load(s), let wid = st.windowID, let safari = Safari.pid,
           st.safariPID == nil || st.safariPID == safari, Safari.windowAlive(wid) == true {
            Safari.close(wid)
            FileHandle.standardError.write(Data("\(ISO8601DateFormatter().string(from: Date())) watcher: the helper exited without a down; closed agent window \(wid)\n".utf8))
        }
        exit(0)
    }
}
