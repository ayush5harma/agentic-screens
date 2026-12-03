import AgenticScreensCore
import AppKit

/// What `up` (or the selftest) tells a helper on its command line.
struct HelperConfig {
    var session = ""
    var slot = 1
    var screen = ""
    var url = ""
    var record = true
    var fps = 5
    var recordingsDir: URL?
    var stateDir = URL(fileURLWithPath: ".")
    /// The selftest's stand-in for the owner's display: no recording, no PiP.
    var standin = false

    static func parse(_ args: [String]) -> HelperConfig? {
        var c = HelperConfig()
        var i = 0
        func next() -> String? {
            i += 1
            return i < args.count ? args[i] : nil
        }
        while i < args.count {
            switch args[i] {
            case "--session": c.session = next() ?? ""
            case "--slot": c.slot = Int(next() ?? "") ?? 0
            case "--screen": c.screen = next() ?? ""
            case "--url": c.url = next() ?? ""
            case "--record": c.record = next() == "1"
            case "--fps": c.fps = Int(next() ?? "") ?? 5
            case "--recordings-dir": c.recordingsDir = next().map { URL(fileURLWithPath: $0, isDirectory: true) }
            case "--state-dir": c.stateDir = URL(fileURLWithPath: next() ?? ".", isDirectory: true)
            case "--standin": c.standin = true
            default: return nil
            }
            i += 1
        }
        return c.screen.isEmpty ? nil : c
    }
}

/// The per-session helper: owns the virtual display (it lives exactly as long
/// as this process), the recorder and the PiP, and answers the CLI on
/// `helper.sock` in the session directory.
final class HelperApp: NSObject, NSApplicationDelegate {
    let config: HelperConfig
    private var screen: VirtualScreen?
    private var server: SocketServer?
    private var recorder: Recorder?
    private var recordingStarted: Bool?
    private var pip: PiPController?
    private var timeline: Timeline
    private var forwarder: InputForwarder?
    private var finalized: HelperResponse?
    private var finalizeWaiters: [(HelperResponse) -> Void]?
    private var sources: [DispatchSourceProtocol] = []
    private var timers: [Timer] = []
    private let started = Date()
    private var stateMissingSince: Date?
    private var shuttingDown = false

    /// What `status` answers, kept current on main and read from the socket's
    /// client threads without waiting for main.
    private let snapshotLock = NSLock()
    private var snapshotValue = HelperResponse(ok: true)

    init(config: HelperConfig) {
        self.config = config
        timeline = Timeline(session: config.session, url: RecordingName.redactedURL(config.url), screen: config.screen, start: Date())
    }

    static func run(_ config: HelperConfig) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = HelperApp(config: config)
        app.delegate = delegate
        app.run()
        exit(0)
    }

    private func log(_ message: String) {
        FileHandle.standardError.write(Data("\(ISO8601DateFormatter().string(from: Date())) \(message)\n".utf8))
    }

    private var wantsRecording: Bool { config.record && !config.standin }
    private var partialURL: URL { config.stateDir.appendingPathComponent("recording.partial.mp4") }

    /// The selftest's displays carry their own product ids, so macOS never
    /// mistakes them for (or remembers them as) a real session's screens.
    private var product: UInt32 {
        if config.standin { return 0x53F1 }
        let base: UInt32 = ProcessInfo.processInfo.environment["AGENTIC_SCREENS_SELFTEST"] == "1" ? 0x5390 : 0x5300
        return base + UInt32(config.slot)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        FileManager.default.changeCurrentDirectoryPath(config.stateDir.path)
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            s.setEventHandler { [weak self] in self?.shutdown(reason: "signal \(sig)") }
            s.resume()
            sources.append(s)
        }
        if Env.string("AGENTIC_SCREENS_DEBUG_EVENTS") == "1" {
            NSEvent.addLocalMonitorForEvents(matching: .any) { [weak self] e in
                self?.log("event type=\(e.type.rawValue) window=\(e.windowNumber) loc=\(e.locationInWindow)")
                return e
            }
        }
        refreshSnapshot()
        let server = SocketServer(snapshot: { [weak self] in self?.currentSnapshot() ?? HelperResponse(ok: false, error: "shutting down") },
                                  handler: { [weak self] req, reply in self?.handle(req, reply: reply) })
        do { try server.start() } catch {
            log("could not listen on \(ControlSocket.name): \(error)")
            exit(1)
        }
        self.server = server

        guard let screen = VirtualScreen(name: config.screen, product: product, serial: product & 0xFF, onTerminate: { [weak self] in
            DispatchQueue.main.async {
                self?.log("the WindowServer terminated the virtual display")
                self?.shutdown(reason: "display terminated")
            }
        }) else {
            log("CoreGraphics would not create the \"\(config.screen)\" virtual display")
            exit(1)
        }
        self.screen = screen
        let others = VirtualScreen.onlineDisplays().filter { $0 != screen.displayID }.map { CGDisplayBounds($0) }
        let x: Int32
        if config.standin {
            // Left of everything, so it never sits where an agent screen goes.
            x = Int32((others.map(\.minX).min() ?? 0) - CGFloat(VirtualScreen.width))
        } else {
            // agent-screen's layout: screen k at mainWidth + (k-1)*1920, top-aligned.
            x = Int32(CGDisplayBounds(CGMainDisplayID()).width) + Int32((config.slot - 1) * VirtualScreen.width)
        }
        screen.place(x: x, y: 0)
        timers.append(Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.refreshSnapshot() })
        if !config.standin {
            timers.append(Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.watchdog() })
        }
        waitForScreen(deadline: Date().addingTimeInterval(10), wantedX: CGFloat(x))
    }

    /// Ready once NSScreen lists the display (Safari learns of screens the
    /// same way), then start recording.
    private func waitForScreen(deadline: Date, wantedX: CGFloat) {
        guard let screen else { return }
        let listed = NSScreen.screens.contains { $0.displayID == screen.displayID }
        if listed, let b = screen.bounds {
            if b.minX != wantedX { log("\"\(config.screen)\" is at x=\(Int(b.minX)), not \(Int(wantedX)); using it there") }
            log("\"\(config.screen)\" is display \(screen.displayID) at \(b)")
            startRecording(bounds: b)
            return
        }
        guard Date() < deadline else {
            log("\"\(config.screen)\" did not appear in NSScreen within 10 s")
            exit(1)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.waitForScreen(deadline: deadline, wantedX: wantedX)
        }
    }

    private func startRecording(bounds: CGRect) {
        guard wantsRecording, let screen else {
            refreshSnapshot()
            return
        }
        let r = Recorder(displayID: screen.displayID, size: bounds.size, fps: config.fps, url: partialURL)
        recorder = r
        r.start { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.recordingStarted = error == nil
                self.timeline.start = Date()
                if let error { self.log("recording is off: \(error)") } else { self.log("recording into \(self.config.stateDir.path)") }
                self.saveTimeline()
                self.refreshSnapshot()
            }
        }
    }

    /// A helper nobody will ever `down` goes by itself: when the `up` that
    /// started it never handed over a window (it died halfway), or when its
    /// session's state is gone.
    private func watchdog() {
        guard !shuttingDown else { return }
        if forwarder == nil, Date().timeIntervalSince(started) > Env.helperWait + Env.tabWait + 60 {
            return shutdown(reason: "no agent window was handed over; the up that started this helper must have died")
        }
        let stateExists = FileManager.default.fileExists(atPath: config.stateDir.appendingPathComponent("state.json").path)
        if stateExists {
            stateMissingSince = nil
        } else if let since = stateMissingSince {
            if Date().timeIntervalSince(since) >= 5 { shutdown(reason: "the session's state is gone") }
        } else {
            stateMissingSince = Date()
        }
    }

    // MARK: status snapshot

    private func currentSnapshot() -> HelperResponse {
        snapshotLock.withLock { snapshotValue }
    }

    private func refreshSnapshot() {
        var r = HelperResponse(ok: true)
        r.pid = getpid()
        r.displayID = screen?.displayID
        r.screen = config.screen
        let ready = screen?.bounds != nil && (recordingStarted != nil || !wantsRecording)
        r.bounds = ready ? screen?.bounds.map(Rect.init) : nil
        r.screenCapture = CGPreflightScreenCaptureAccess()
        r.accessibility = InputForwarder.trusted
        let stats = recorder?.snapshot
        r.recording = wantsRecording ? recordingStarted.map { $0 && stats?.running == true } : false
        r.recordingPaused = stats?.paused
        r.recordingError = stats?.failure ?? (wantsRecording ? nil : "recording is off for this session")
        r.recordingFrames = stats?.frames
        r.finalizing = finalizeWaiters != nil
        if let pip {
            r.pip = pip.isShown
            r.pipWindowNumber = pip.panel?.windowNumber
            r.pipImage = pip.imageRect.map(Rect.init)
            r.pipFrames = pip.frames
            r.pipColours = pip.colours
            r.inputMode = pip.inputMode
            r.pipKey = pip.panel?.isKeyWindow ?? false
            if let n = pip.notice { r.error = n }
        } else {
            r.pip = false
        }
        r.forwardedEvents = forwarder?.posted
        snapshotLock.withLock { snapshotValue = r }
    }

    // MARK: requests (on main)

    private func handle(_ req: HelperRequest, reply: @escaping (HelperResponse) -> Void) {
        defer { refreshSnapshot() }
        switch req.cmd {
        case .status:
            refreshSnapshot()
            reply(currentSnapshot())
        case .window:
            // Once: the agent window cannot be swapped for another afterwards.
            guard forwarder == nil else { return reply(HelperResponse(ok: false, error: "the agent window is already set")) }
            guard let wid = req.windowID, let pid = req.pid,
                  NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == Safari.bundleID else {
                return reply(HelperResponse(ok: false, error: "window needs window_id and Safari's pid"))
            }
            let f = InputForwarder(pid: pid, windowID: CGWindowID(wid))
            if Env.string("AGENTIC_SCREENS_DEBUG_EVENTS") == "1" { f.log = { [weak self] in self?.log($0) } }
            forwarder = f
            pip?.forwarder = f
            watchSafari(pid)
            reply(HelperResponse(ok: true))
        case .peek:
            reply(peek(on: req.on ?? true, owner: req.display))
        case .event:
            event(req.name ?? "event", req.detail)
            reply(HelperResponse(ok: true))
        case .attached:
            pip?.setInputMode(false)
            if Env.string("AGENTIC_SCREENS_RECORD_ATTACHED") == "1", let f = forwarder {
                recorder?.follow(windowID: f.windowID)
                event("attach", "the owner holds the window; recording follows it (AGENTIC_SCREENS_RECORD_ATTACHED=1)")
            } else {
                recorder?.pause()
                event("attach", "the owner holds the window; recording paused (black in the video) until detach")
            }
            reply(HelperResponse(ok: true))
        case .detached:
            if Env.string("AGENTIC_SCREENS_RECORD_ATTACHED") == "1" { recorder?.followDisplay() } else { recorder?.resume() }
            event("detach", "the window is back on the agent screen; recording resumed")
            reply(HelperResponse(ok: true))
        case .finalize:
            finalize(reply)
        case .quit:
            reply(HelperResponse(ok: true))
            shutdown(reason: "quit")
        }
    }

    /// If Safari quits, its windows are gone: finish the recording and go.
    private func watchSafari(_ pid: pid_t) {
        let src = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        src.setEventHandler { [weak self] in self?.shutdown(reason: "Safari quit") }
        src.resume()
        sources.append(src)
    }

    private func peek(on: Bool, owner: CGDirectDisplayID?) -> HelperResponse {
        guard let screen, !config.standin else { return HelperResponse(ok: false, error: "no agent screen") }
        if on {
            let p = pip ?? PiPController(displayID: screen.displayID, title: "\(config.screen) — \(config.session)")
            p.forwarder = forwarder
            p.onEvent = { [weak self] name, detail in self?.event(name, detail) }
            pip = p
            if let error = p.show(ownerDisplay: owner ?? CGMainDisplayID()) { return HelperResponse(ok: false, error: error) }
            event("peek on", nil)
        } else {
            pip?.hide()
            event("peek off", nil)
        }
        refreshSnapshot()
        var r = currentSnapshot()
        r.error = nil
        return r
    }

    private func event(_ name: String, _ detail: String?) {
        log("timeline: \(name)\(detail.map { " -- \($0)" } ?? "")\(recorder.map { " [frames \($0.snapshot.frames)]" } ?? "")")
        timeline.add(name, detail: detail)
        saveTimeline()
        refreshSnapshot()
    }

    private func saveTimeline() {
        guard wantsRecording, let data = try? timeline.encoded() else { return }
        try? data.write(to: config.stateDir.appendingPathComponent("timeline.json"), options: .atomic)
    }

    // MARK: finishing

    /// One finalize at a time: a second request (a `down` racing a signal)
    /// waits for the first and gets the same answer.
    private func finalize(_ reply: @escaping (HelperResponse) -> Void) {
        if let finalized { return reply(finalized) }
        if finalizeWaiters != nil {
            finalizeWaiters?.append(reply)
            return
        }
        guard wantsRecording, let recorder else {
            let r = HelperResponse(ok: true)
            finalized = r
            return reply(r)
        }
        finalizeWaiters = [reply]
        refreshSnapshot()
        timeline.end = Date()
        let timeline = self.timeline
        let config = self.config
        let partial = partialURL
        recorder.finish { [weak self] error in
            // File moves into a synced folder can be slow (a cross-volume
            // copy): off main, so status stays answered meanwhile.
            DispatchQueue.global().async {
                let r = Self.placeFiles(error: error, timeline: timeline, config: config, partial: partial)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.finalized = r
                    self.log("finalized: video \(r.video ?? "none") \(r.recordingError ?? "")")
                    let waiters = self.finalizeWaiters ?? []
                    self.finalizeWaiters = nil
                    self.refreshSnapshot()
                    waiters.forEach { $0(r) }
                }
            }
        }
    }

    private static func placeFiles(error: String?, timeline: Timeline, config: HelperConfig, partial: URL) -> HelperResponse {
        var timeline = timeline
        var r = HelperResponse(ok: true)
        r.recordingError = error
        guard let dir = config.recordingsDir else { return r }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let base = RecordingName.baseName(start: timeline.start, session: config.session, url: config.url)
            let exists = { (u: URL) in FileManager.default.fileExists(atPath: u.path) }
            if error == nil {
                let video = RecordingName.uniqueURL(in: dir, base: base, ext: "mp4", exists: exists)
                try FileMoves.moveIntoPlace(partial, to: video)
                timeline.video = video.lastPathComponent
                r.video = video.path
            }
            let stem = r.video.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? base
            let json = dir.appendingPathComponent("\(stem).json")
            let md = dir.appendingPathComponent("\(stem).md")
            try FileMoves.writeIntoPlace(timeline.encoded(), to: json)
            try FileMoves.writeIntoPlace(Data(timeline.markdown().utf8), to: md)
            r.timelineJSON = json.path
            r.timelineMarkdown = md.path
        } catch {
            r.recordingError = "could not move the recording into \(dir.path): \(error.localizedDescription); it stays in the session directory"
        }
        return r
    }

    /// Finish the recording if nobody did, close the agent window if this is
    /// not a `down`, then exit; the display goes with the process.
    private func shutdown(reason: String) {
        guard !shuttingDown else { return }
        shuttingDown = true
        log("shutting down: \(reason)")
        pip?.hide()
        // Not a `down` (which closes the window itself before `quit`): close
        // the agent window here, or it lands on the owner's display when this
        // display goes.
        if reason != "quit", let forwarder {
            log(forwarder.closeAgentWindow() ? "closed agent window \(forwarder.windowID)" : "could not close agent window \(forwarder.windowID); the watcher or the next command will")
        }
        let finish = { [weak self] in
            self?.server?.stop()
            exit(0)
        }
        if wantsRecording, finalized == nil, recorder != nil {
            finalize { _ in finish() }
            DispatchQueue.main.asyncAfter(deadline: .now() + Env.finalizeWait) { finish() }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { finish() }
        }
    }
}
