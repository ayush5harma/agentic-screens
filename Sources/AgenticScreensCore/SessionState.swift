import Foundation

/// One session's state file, `<state root>/<session>/state.json`. Field
/// names follow agent-screen's (snake_case on disk). Written by the CLI
/// only; the helper keeps its own timeline and answers on its socket.
public struct SessionState: Codable, Equatable, Sendable {
    public var session: String
    public var slot: Int
    public var screen: String
    public var url: String
    public var created: Int
    public var displayID: UInt32?
    public var windowID: Int?
    public var tabID: String?
    public var safariPID: Int32?
    public var helperPID: Int32?
    public var peek = false
    public var attached = false
    public var attachedAt: Int?
    public var prevFront: String?
    public var detachedAt: Int?
    /// What the agent asked the owner for (`need`).
    public var needed: String?
    public var neededAt: Int?
    /// Set by detach or resume; wait-owner consumes it.
    public var released = false
    /// True while a wait-owner blocks.
    public var waiting = false
    public var record = true
    /// The helper's start time (microseconds since the epoch, from the
    /// kernel), so a recorded pid is only ever signalled while it is still
    /// that helper and not a process that reused the number.
    public var helperStart: UInt64?

    public init(session: String, slot: Int, screen: String, url: String, created: Int) {
        self.session = session
        self.slot = slot
        self.screen = screen
        self.url = url
        self.created = created
    }

    enum CodingKeys: String, CodingKey {
        case session, slot, screen, url, created, peek, attached, needed, released, waiting, record
        case displayID = "display_id"
        case windowID = "window_id"
        case tabID = "tab_id"
        case safariPID = "safari_pid"
        case helperPID = "helper_pid"
        case attachedAt = "attached_at"
        case prevFront = "prev_front"
        case detachedAt = "detached_at"
        case neededAt = "needed_at"
        case helperStart = "helper_start"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        session = try c.decode(String.self, forKey: .session)
        slot = try c.decode(Int.self, forKey: .slot)
        screen = try c.decode(String.self, forKey: .screen)
        url = try c.decode(String.self, forKey: .url)
        created = try c.decode(Int.self, forKey: .created)
        displayID = try c.decodeIfPresent(UInt32.self, forKey: .displayID)
        windowID = try c.decodeIfPresent(Int.self, forKey: .windowID)
        tabID = try c.decodeIfPresent(String.self, forKey: .tabID)
        safariPID = try c.decodeIfPresent(Int32.self, forKey: .safariPID)
        helperPID = try c.decodeIfPresent(Int32.self, forKey: .helperPID)
        peek = try c.decodeIfPresent(Bool.self, forKey: .peek) ?? false
        attached = try c.decodeIfPresent(Bool.self, forKey: .attached) ?? false
        attachedAt = try c.decodeIfPresent(Int.self, forKey: .attachedAt)
        prevFront = try c.decodeIfPresent(String.self, forKey: .prevFront)
        detachedAt = try c.decodeIfPresent(Int.self, forKey: .detachedAt)
        needed = try c.decodeIfPresent(String.self, forKey: .needed)
        neededAt = try c.decodeIfPresent(Int.self, forKey: .neededAt)
        released = try c.decodeIfPresent(Bool.self, forKey: .released) ?? false
        waiting = try c.decodeIfPresent(Bool.self, forKey: .waiting) ?? false
        record = try c.decodeIfPresent(Bool.self, forKey: .record) ?? true
        helperStart = try c.decodeIfPresent(UInt64.self, forKey: .helperStart)
    }

    public var summary: SessionSummary {
        SessionSummary(id: session, url: url, attached: attached, needed: needed)
    }
}

/// The per-session directories under one state root.
public struct StateStore: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    public func directory(_ session: String) -> URL { root.appendingPathComponent(session, isDirectory: true) }
    public func stateURL(_ session: String) -> URL { directory(session).appendingPathComponent("state.json") }

    /// Every session with a state file, sorted.
    public func sessions() -> [String] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { !$0.hasPrefix(".") && fm.fileExists(atPath: stateURL($0).path) }.sorted()
    }

    public func exists(_ session: String) -> Bool { FileManager.default.fileExists(atPath: stateURL(session).path) }

    public func load(_ session: String) throws -> SessionState {
        try JSONDecoder().decode(SessionState.self, from: Data(contentsOf: stateURL(session)))
    }

    /// Make the session's directory (private to the user: it holds the
    /// helper's control socket) and write its first state. Only `up` does
    /// this; every later write needs the directory to exist, so a write that
    /// loses a race with `down` fails instead of bringing the session back.
    public func create(_ state: SessionState) throws {
        try FileManager.default.createDirectory(at: directory(state.session), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try save(state)
    }

    /// Written to a temporary name and renamed, so a reader never sees half.
    public func save(_ state: SessionState) throws {
        let dir = directory(state.session)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            throw POSIXError(.ENOENT)
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let tmp = dir.appendingPathComponent("state.json.\(getpid()).\(UInt32.random(in: 0...UInt32.max))")
        try enc.encode(state).write(to: tmp)
        if rename(tmp.path, stateURL(state.session).path) != 0 {
            let err = errno
            try? FileManager.default.removeItem(at: tmp)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }
    }

    /// Read, change and write under an exclusive lock, since wait-owner (the
    /// agent's shell) and attach/detach (the owner's) write the same file.
    @discardableResult
    public func update(_ session: String, _ change: (inout SessionState) throws -> Void) throws -> SessionState {
        try locked(session) {
            var state = try load(session)
            try change(&state)
            try save(state)
            return state
        }
    }

    /// Delete the session, under the same lock as `update`, so an update that
    /// loaded before the delete cannot write the session back.
    public func remove(_ session: String) {
        _ = try? locked(session) { try FileManager.default.removeItem(at: directory(session)) }
    }

    private func locked<T>(_ session: String, _ body: () throws -> T) throws -> T {
        let fd = open(directory(session).appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOENT) }
        defer { close(fd) }
        flock(fd, LOCK_EX)
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
}
