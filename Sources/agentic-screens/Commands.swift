import AgenticScreensCore
import AppKit

/// Held while `up` chooses a screen and opens its window, and while stale
/// sessions are cleared: both assume nobody else is doing it at the same
/// moment. flock(2) is released by the kernel if the holder dies, so there
/// is no stale lock to recover.
final class RootLock {
    private let fd: Int32

    init(root: URL, wait: Double) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        fd = open(root.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw fail("could not open the lock in \(root.path)") }
        let deadline = Date().addingTimeInterval(wait)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard Date() < deadline else {
                close(fd)
                throw fail("another \(progName) up holds \(root.path)/.lock; gave up after \(Int(wait))s")
            }
            usleep(100_000)
        }
    }

    deinit {
        flock(fd, LOCK_UN)
        close(fd)
    }
}

/// Where a session's helper stands.
enum HelperState {
    case live(HelperResponse)
    /// Listening but not answering in time, or its socket is gone while its
    /// process lives: busy, never to be treated as gone.
    case busy(String)
    /// Nothing listens AND the recorded helper process is not running.
    case dead
}

/// Whether the recorded window is still the agent's.
enum WindowOwnership {
    case owned(Int)
    case gone
    /// Safari restarted since `up`: the recorded number may be the owner's now.
    case safariRestarted(Int)
    /// Safari did not answer.
    case unknown(Int)
}

struct CLI {
    var session: String?
    var record: Bool
    let store = StateStore(root: Env.stateRoot)

    static let usage = "usage: \(progName) [--session <id>] [--no-record] up <url> | peek [on|off] | down | status | need <what> | wait-owner [timeout_s] | attach | detach | resume | selftest"

    /// The shim asked for agent-screen's exact output.
    var compat: Bool { progName == "agent-screen" }

    // MARK: helper plumbing

    func helper(_ s: String, _ req: HelperRequest, timeout: Double = 10) -> HelperResponse? {
        ControlSocket.send(req, dir: store.directory(s), timeout: timeout)
    }

    func helperState(_ s: String, _ st: SessionState?) -> HelperState {
        switch ControlSocket.call(HelperRequest(.status), dir: store.directory(s), timeout: 3) {
        case .ok(let r): return .live(r)
        case .unresponsive(let why): return .busy(why)
        case .absent:
            return ProcessIdentity.isHelper(pid: st?.helperPID, start: st?.helperStart)
                ? .busy("its socket is gone but its process \(st?.helperPID ?? 0) is running") : .dead
        }
    }

    /// The helper's status when it is alive and answering.
    func live(_ s: String) -> HelperResponse? {
        if case .live(let r) = helperState(s, try? store.load(s)) { return r }
        return nil
    }

    func event(_ s: String, _ name: String, _ detail: String? = nil) {
        _ = helper(s, HelperRequest(.event, name: name, detail: detail), timeout: 3)
    }

    /// Point at one session (agent-screen's rules), or nil when none exists.
    func select(_ intent: SelectionIntent) throws -> String? {
        let summaries = store.sessions().compactMap { try? store.load($0).summary }
        switch SessionRules.select(explicit: session, sessions: summaries, intent: intent) {
        case .named(let id), .only(let id): return id
        case .none: return nil
        case .invalid(let id): throw fail("not a session id: \(id)", .usage)
        case .ambiguous(let list):
            say("\(list.count) \(progName) sessions are running; pass --session <id> or set \(sessionVariable):")
            SessionRules.ambiguityLines(list).forEach { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
            throw Exit(code: .usage)
        }
    }

    func load(_ s: String?) throws -> SessionState {
        guard let s, let st = try? store.load(s) else { throw fail("no agent run; \(progName) up <url> first") }
        return st
    }

    /// A recorded window id is only trusted inside the Safari process that
    /// made it: after a Safari restart the same number may be the owner's.
    func ownership(_ st: SessionState) -> WindowOwnership {
        guard let wid = st.windowID, let pid = Safari.pid else { return .gone }
        if let made = st.safariPID, made != pid { return .safariRestarted(wid) }
        switch Safari.windowAlive(wid) {
        case true?: return .owned(wid)
        case false?: return .gone
        case nil: return .unknown(wid)
        }
    }

    /// The window of a live run, or exit 1 naming what is wrong.
    func liveWindow(_ st: SessionState) throws -> Int {
        guard st.windowID != nil else { throw fail("no agent run; \(progName) up <url> first") }
        switch ownership(st) {
        case .owned(let wid): return wid
        case .gone:
            throw fail("agent window \(st.windowID ?? 0) is gone (closed, or left with no tab); \(progName) down clears the state")
        case .safariRestarted(let wid):
            throw fail("Safari restarted since up, so window id \(wid) may be the owner's now; it is not touched -- \(progName) down")
        case .unknown(let wid):
            throw fail("Safari did not answer about window \(wid); try again")
        }
    }

    // MARK: teardown

    struct Teardown {
        var closed = true
        var video: String?
        var timeline: String?
    }

    /// Finish the recording, close exactly the recorded window, then let the
    /// helper go (its display goes with it: close first, then disconnect, so
    /// the window never lands on the owner's display). Leaves everything up
    /// and returns closed = false when the window would not close or Safari
    /// did not answer.
    @discardableResult
    func teardown(_ s: String) -> Teardown {
        var t = Teardown()
        let st = try? store.load(s)
        if case .live = helperState(s, st) {
            event(s, "down")
            if let f = helper(s, HelperRequest(.finalize), timeout: Env.finalizeWait) {
                t.video = f.video
                t.timeline = f.timelineMarkdown
                if st?.record == true, f.video == nil { say("recording: \(f.recordingError ?? "no movie was written")") }
            }
        }
        if let st {
            switch ownership(st) {
            case .owned(let wid):
                Safari.close(wid)
                if Safari.windowAlive(wid) != false {
                    say("Safari would not close window \(wid); the screen stays connected so the window stays off the owner's display -- retry \(progName) down")
                    t.closed = false
                    return t
                }
            case .unknown(let wid):
                say("Safari did not answer about window \(wid); the screen stays connected so the window stays off the owner's display -- retry \(progName) down")
                t.closed = false
                return t
            case .safariRestarted(let wid):
                say("Safari restarted since up; window id \(wid) is not touched")
            case .gone:
                break
            }
        }
        stopHelper(s, st)
        if t.video == nil { t.video = salvage(s, st) }
        keepLog(s)
        let left = Self.leftoverRecordings(in: store.directory(s))
        if left.isEmpty {
            store.remove(s)
        } else {
            let orphans = store.root.appendingPathComponent("orphans", isDirectory: true)
            let dest = orphans.appendingPathComponent("\(s)-\(now())", isDirectory: true)
            try? FileManager.default.createDirectory(at: orphans, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if (try? FileManager.default.moveItem(at: store.directory(s), to: dest)) != nil {
                say("kept \(left.count) recording file(s) that could not be moved into place: \(dest.path)")
            } else {
                say("kept session directory \(store.directory(s).path): it holds \(left.count) recording file(s)")
            }
        }
        return t
    }

    /// The helper's log outlives its session in `<state root>/logs/`, the
    /// newest 20 kept, for looking into a run after the fact.
    private func keepLog(_ s: String) {
        let fm = FileManager.default
        let logs = store.root.appendingPathComponent("logs", isDirectory: true)
        let src = store.directory(s).appendingPathComponent("helper.log")
        guard fm.fileExists(atPath: src.path), (try? fm.createDirectory(at: logs, withIntermediateDirectories: true)) != nil else { return }
        let dst = logs.appendingPathComponent("\(s).log")
        try? fm.removeItem(at: dst)
        try? fm.moveItem(at: src, to: dst)
        let all = ((try? fm.contentsOfDirectory(at: logs, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da > db
            }
        all.dropFirst(20).forEach { try? fm.removeItem(at: $0) }
    }

    /// Ask the helper to quit; signal it only while its pid is still the
    /// helper that was started (kernel start time and executable), never a
    /// process that reused the number. A finalizing helper gets the full
    /// finalize deadline before anything stronger.
    private func stopHelper(_ s: String, _ st: SessionState?) {
        _ = helper(s, HelperRequest(.quit), timeout: 3)
        guard let pid = st?.helperPID, let start = st?.helperStart else { return }
        let alive = { () -> Bool in
            ProcessIdentity.reap(pid)
            return ProcessIdentity.isHelper(pid: pid, start: start)
        }
        func wait(_ seconds: Double) {
            let deadline = Date().addingTimeInterval(seconds)
            while alive() && Date() < deadline { usleep(100_000) }
        }
        wait(10)
        guard alive() else { return }
        // SIGTERM makes the helper finish its recording and close its window.
        kill(pid, SIGTERM)
        wait(Env.finalizeWait)
        if alive() {
            say("helper \(pid) did not exit after SIGTERM and \(Int(Env.finalizeWait))s; killing it")
            kill(pid, SIGKILL)
        }
    }

    /// Recording files left in a session directory: the helper's segments
    /// and its joined movie, matched exactly.
    static func leftoverRecordings(in dir: URL) -> [URL] {
        let pattern = try! NSRegularExpression(pattern: #"^recording\.(part[0-9]+|partial)\.mp4$"#)
        return ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).filter { u in
            let name = u.lastPathComponent
            let size = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? Int ?? 0
            return size > 0 && pattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// A helper that died mid-run leaves its fragmented segments (or a joined
    /// movie it could not move) behind; move them next to the others, marked
    /// incomplete. Whatever cannot be moved stays (see teardown).
    private func salvage(_ s: String, _ st: SessionState?) -> String? {
        let dir = store.directory(s)
        let files = Self.leftoverRecordings(in: dir)
        guard let st, st.record, !files.isEmpty else { return nil }
        let dest = Env.recordings.directory
        try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let base = RecordingName.baseName(start: Date(timeIntervalSince1970: TimeInterval(st.created)), session: s, url: st.url) + "-incomplete"
        let exists = { (u: URL) in FileManager.default.fileExists(atPath: u.path) }
        var first: URL?
        for file in files {
            let video = RecordingName.uniqueURL(in: dest, base: base, ext: "mp4", exists: exists)
            guard (try? FileMoves.moveIntoPlace(file, to: video)) != nil else { continue }
            first = first ?? video
        }
        guard let first else { return nil }
        if let data = try? Data(contentsOf: dir.appendingPathComponent("timeline.json")) {
            try? FileMoves.writeIntoPlace(data, to: first.deletingPathExtension().appendingPathExtension("json"))
        }
        say("salvaged the incomplete recording of session \(s) (\(files.count) file(s)): \(first.path)")
        return first.path
    }

    /// Under the RootLock only. Tears down sessions whose helper is dead (and
    /// old enough that it is not still starting), or whose window is gone;
    /// returns the slots still in use, including any whose teardown left the
    /// window open.
    func clearStale(except keep: String? = nil) -> [String: Int] {
        var slots: [String: Int] = [:]
        let youngest = Env.helperWait + Env.tabWait + 30
        for s in store.sessions() where s != keep {
            guard let st = try? store.load(s) else { continue }
            let age = Double(now() - st.created)
            var reason: String?
            switch helperState(s, st) {
            case .busy(let why):
                say("session \(s) is not answering (\(why)); left alone")
            case .dead:
                if age >= youngest { reason = "its helper is gone (screen \(st.screen) went with it)" }
            case .live:
                switch ownership(st) {
                case .gone where st.windowID != nil: reason = "window \(st.windowID ?? 0) is gone"
                case .safariRestarted: reason = "Safari restarted since its up"
                case .gone where age >= youngest: reason = "its up never opened a window"
                default: break
                }
            }
            if let reason {
                say("clearing stale session \(s): \(reason)")
                if teardown(s).closed { continue }
            }
            slots[s] = st.slot
        }
        return slots
    }

    static func describe(_ r: CGRect) -> String {
        "{\(Int(r.minX)), \(Int(r.minY)), \(Int(r.maxX)), \(Int(r.maxY))}"
    }
}

/// Moving finished files into a (possibly synced) folder: under a hidden
/// `.part` name first, then renamed, so a half-written file is never
/// uploaded, and the `.part` is removed if anything fails.
enum FileMoves {
    static func moveIntoPlace(_ src: URL, to dst: URL) throws {
        if rename(src.path, dst.path) == 0 { return }
        guard errno == EXDEV else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let tmp = dst.deletingLastPathComponent().appendingPathComponent(".\(dst.lastPathComponent).part")
        try? FileManager.default.removeItem(at: tmp)
        do {
            try FileManager.default.copyItem(at: src, to: tmp)
            guard rename(tmp.path, dst.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
        try? FileManager.default.removeItem(at: src)
    }

    static func writeIntoPlace(_ data: Data, to dst: URL) throws {
        let tmp = dst.deletingLastPathComponent().appendingPathComponent(".\(dst.lastPathComponent).part")
        do {
            try data.write(to: tmp)
            guard rename(tmp.path, dst.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }
}
