import AgenticScreensCore
import AppKit

extension CLI {
    // MARK: down, status

    func down() throws {
        guard let s = try select(.any), store.exists(s) else {
            say("down: nothing was open")
            return
        }
        let st = try? store.load(s)
        let t = teardown(s)
        guard t.closed else { throw Exit(code: .failed) }
        if let v = t.video { out("recording=\(v)") }
        if let m = t.timeline { out("timeline=\(m)") }
        say("down: session \(s), window \(st?.windowID.map(String.init) ?? "none") closed, \"\(st?.screen ?? "?")\" disconnected")
    }

    /// Read-only: a stale session is reported, never cleared here (`up`
    /// clears under the root lock; `down` clears the one named).
    func status() throws {
        if let session {
            guard SessionRules.isValidSessionID(session) else { throw fail("not a session id: \(session)", .usage) }
            statusOne(session)
            return
        }
        let all = store.sessions()
        guard !all.isEmpty else {
            out("sessions: none")
            if !compat { out("recordings: \(Env.recordings.directory.path) (\(Env.recordings.source))") }
            return
        }
        for (i, s) in all.enumerated() {
            if i > 0 { out("") }
            statusOne(s)
        }
    }

    /// agent-screen's lines, in its order and format; the extras only when
    /// not called as agent-screen.
    private func statusOne(_ s: String) {
        out("session: \(s)")
        guard let st = try? store.load(s) else {
            out("screen: not connected")
            out("window: none")
            return
        }
        let h = helperState(s, st)
        out("screen name: \(st.screen)")
        if case .live(let r) = h, let b = r.bounds?.cgRect {
            out("screen: connected at \(Self.describe(b))")
        } else {
            out("screen: not connected")
        }
        guard st.windowID != nil else {
            out("window: none")
            return
        }
        let alive: String
        switch ownership(st) {
        case .owned: alive = "alive"
        case .gone, .safariRestarted: alive = "gone"
        case .unknown: alive = "unknown"
        }
        out("window: \(st.windowID ?? 0) \(alive)")
        out("tab_id: \(st.tabID ?? "")")
        out("url: \(st.url)")
        out("age: \(now() - st.created)s")
        let r: HelperResponse? = { if case .live(let r) = h { return r } else { return nil } }()
        out("peek: \((r?.pip ?? st.peek) ? "on" : "off")")
        out("attached: \(st.attached ? "yes" : "no")")
        if let n = st.needed, !n.isEmpty {
            out("needed: \(n) (\(now() - (st.neededAt ?? now())))s ago)")
        } else {
            out("needed: none")
        }
        guard !compat else { return }
        switch h {
        case .live(let r):
            out("helper: running (pid \(r.pid ?? 0), display \(r.displayID ?? 0))")
            if r.inputMode == true { out("input mode: on") }
            if r.recording == true {
                out("recording: \(r.recordingPaused == true ? "paused while attached" : "on"), \(r.recordingFrames ?? 0) frames so far, into \(Env.recordings.directory.path) at down")
            } else {
                out("recording: off\(r.recordingError.map { " (\($0))" } ?? "")")
            }
        case .busy(let why): out("helper: not answering (\(why))")
        case .dead: out("helper: gone -- stale; the next up clears it, or \(progName) --session \(s) down")
        }
        out("waiting: \(st.waiting ? "yes" : "no")")
    }

    // MARK: the owner taking over

    func peek(_ mode: String?) throws {
        let m = mode ?? "on"
        guard m == "on" || m == "off" else { throw usageExit() }
        let s = try select(.needed)
        let st = try load(s)
        guard st.windowID != nil else { throw fail("no agent run to peek at; \(progName) up <url> first") }
        guard let r = helper(st.session, HelperRequest(.peek, on: m == "on", display: Env.ownerDisplay)) else {
            throw fail("the helper of session \(st.session) is not answering; \(progName) down cleans up")
        }
        guard r.ok else { throw fail("peek \(m) failed: \(r.error ?? "unknown")") }
        try store.update(st.session) { $0.peek = m == "on" }
        if m == "on", r.screenCapture == false {
            say("the picture-in-picture stays black without Screen Recording for \(Env.grantee): System Settings > Privacy & Security > Screen & System Audio Recording")
        }
        say("peek \(m)")
    }

    func need(_ words: [String]) throws {
        let text = String(words.joined(separator: " ").map { "\n\r\t".contains($0) ? " " : $0 })
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { throw usageExit() }
        let s = try select(.any)
        let st = try load(s)
        _ = try liveWindow(st)
        let sid = st.session
        let peek = helper(sid, HelperRequest(.peek, on: true, display: Env.ownerDisplay))?.ok == true
        if !peek { say("could not turn the picture-in-picture on; notifying anyway") }
        // Written before the notification, so an owner who attaches at once finds it.
        try store.update(sid) {
            $0.needed = text
            $0.neededAt = now()
            $0.released = false
            $0.peek = peek
        }
        event(sid, "need", text)
        if Env.notify, !Safari.notify(text, subtitle: "run: \(progName) attach") { say("the notification did not post") }
        say("Agent needs you: \(text) -- run: \(progName) attach")
    }

    /// Released by a detach or a resume since the last need: a flag rather
    /// than a poll of `attached`, so an attach and detach between two polls
    /// still count.
    func waitOwner(_ arg: String?) throws {
        let timeout = Int(arg ?? "900") ?? -1
        guard timeout >= 0 else { throw usageExit() }
        let s = try select(.any)
        let st = try load(s)
        guard st.windowID != nil else { throw fail("no agent run to wait on") }
        let sid = st.session
        _ = try? store.update(sid) { $0.waiting = true }
        defer { _ = try? store.update(sid) { $0.waiting = false } }
        let start = Date()
        while true {
            guard let cur = try? store.load(sid) else { throw fail("the agent run was torn down (\(progName) down) while waiting") }
            if cur.released {
                _ = try? store.update(sid) {
                    $0.needed = nil
                    $0.neededAt = nil
                    $0.released = false
                }
                event(sid, "released", "wait-owner returned")
                say("released: the owner is done; re-read the page and continue")
                return
            }
            switch ownership(cur) {
            case .gone: throw fail("agent window \(cur.windowID ?? 0) is gone (the owner closed it?); run \(progName) down")
            case .safariRestarted: throw fail("Safari restarted while waiting; run \(progName) down")
            case .owned, .unknown: break
            }
            if Date().timeIntervalSince(start) >= Double(timeout) {
                event(sid, "wait-owner timed out", cur.needed)
                say("timed out after \(timeout)s waiting for the owner (needed: \(cur.needed ?? "")); report it, then \(progName) down")
                throw Exit(code: .timedOut)
            }
            usleep(useconds_t(Env.poll * 1_000_000))
        }
    }

    func resume() throws {
        let s = try select(.any)
        let st = try load(s)
        guard st.windowID != nil else { throw fail("no agent run to resume") }
        try store.update(st.session) { $0.released = true }
        event(st.session, "resume")
        say("resume: a waiting agent continues")
    }

    /// The owner's display: AGENTIC_SCREENS_OWNER_DISPLAY, else the main one.
    var ownerScreen: NSScreen? {
        let id = Env.ownerDisplay ?? CGMainDisplayID()
        return NSScreen.screens.first { $0.displayID == id }
    }

    func attach() throws {
        let s = try select(.needed)
        let st = try load(s)
        let wid = try liveWindow(st)
        let sid = st.session
        if st.attached {
            say("already attached; bringing window \(wid) to the front again")
        } else {
            guard let owner = ownerScreen, let mainHeight = NSScreen.screens.first?.frame.height else {
                throw fail("could not find the owner's display \(Env.ownerDisplay.map(String.init) ?? "main")")
            }
            let visible = PiPGeometry.topLeftRect(fromCocoa: owner.visibleFrame, mainHeight: mainHeight)
            guard let cur = Safari.bounds(wid) else { throw fail("could not read window \(wid)'s bounds") }
            let screen = live(sid)?.bounds?.cgRect ?? cur
            Safari.setBounds(wid, PiPGeometry.attachFrame(window: cur, screen: screen, visible: visible))
            guard let got = Safari.bounds(wid), PiPGeometry.isCentred(got, in: visible) else {
                throw fail("window \(wid) did not move onto the owner's display; it is still on \"\(st.screen)\", not attached")
            }
            // Read before Safari is activated, which would make Safari the answer.
            let front = Safari.stableFrontApp()
            try store.update(sid) {
                $0.attached = true
                $0.prevFront = front
                $0.attachedAt = now()
            }
            _ = helper(sid, HelperRequest(.attached))
        }
        guard Safari.raiseAndActivate(wid) else {
            throw fail("Safari would not bring window \(wid) to the front; it is on the owner's display")
        }
        say("attached: window \(wid) is on the owner's display, in front; run \(progName) detach when done")
    }

    func detach() throws {
        let s = try select(.attached)
        let st = try load(s)
        let wid = try liveWindow(st)
        let sid = st.session
        guard st.attached else {
            say("not attached; nothing to hand back")
            return
        }
        guard let screen = live(sid)?.bounds?.cgRect else {
            throw fail("the agent screen is gone (its helper exited); window \(wid) stays on the owner's display -- run \(progName) down")
        }
        Safari.setBounds(wid, screen)
        guard let got = Safari.bounds(wid), PiPGeometry.isCentred(got, in: screen) else {
            throw fail("window \(wid) did not move back onto \"\(st.screen)\"; still attached")
        }
        var prev = st.prevFront ?? ""
        if prev.isEmpty || prev == Safari.bundleID || prev == Safari.loginWindow { prev = Env.fallbackFront }
        try store.update(sid) {
            $0.attached = false
            $0.released = true
            $0.detachedAt = now()
            $0.prevFront = nil
        }
        _ = helper(sid, HelperRequest(.detached))
        if !Safari.activate(bundleID: prev) { say("could not activate \(prev); Safari may still be frontmost") }
        say("detached: window \(wid) is back on \"\(st.screen)\"; \(prev) is frontmost")
    }
}
