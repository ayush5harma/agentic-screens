import AgenticScreensCore
import Foundation

/// The helper's control socket: `<session dir>/helper.sock`, one JSON
/// request line in, one JSON response line out, then close.
///
/// sun_path holds 104 bytes and a 64-character session id under
/// ~/.local/state can exceed it, so both ends address the socket by its
/// name relative to the session directory: the helper runs with that
/// directory as its cwd, and the client changes into it just to connect.
enum ControlSocket {
    static let name = "helper.sock"

    enum Reply {
        case ok(HelperResponse)
        /// Nothing listens: the socket file is missing (ENOENT) or refuses
        /// (ECONNREFUSED). Together with a dead helper pid, this is "stale".
        case absent
        /// Something listens but did not answer in time, or answered garbage:
        /// a busy helper, never to be treated as gone.
        case unresponsive(String)
    }

    private static func address(_ path: String) -> (sockaddr_un, socklen_t)? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let cap = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < cap else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        return (addr, socklen_t(MemoryLayout<sockaddr_un>.size))
    }

    private static func connectTo(_ fd: Int32, _ path: String) -> Int32 {
        guard let (a, len) = address(path) else { return ENAMETOOLONG }
        var addr = a
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, len) == 0 }
        }
        return ok ? 0 : errno
    }

    static func call(_ request: HelperRequest, dir: URL, timeout: Double = 10) -> Reply {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .unresponsive("socket: errno \(errno)") }
        defer { close(fd) }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - Double(Int(timeout))) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var nosig: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))

        var err = connectTo(fd, dir.appendingPathComponent(name).path)
        if err == ENAMETOOLONG {
            let cwd = FileManager.default.currentDirectoryPath
            guard FileManager.default.changeCurrentDirectoryPath(dir.path) else { return .absent }
            err = connectTo(fd, name)
            FileManager.default.changeCurrentDirectoryPath(cwd)
        }
        switch err {
        case 0: break
        case ENOENT, ECONNREFUSED: return .absent
        default: return .unresponsive("connect: errno \(err)")
        }
        guard var data = try? JSONEncoder().encode(request) else { return .unresponsive("encode") }
        data.append(0x0A)
        let wrote = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        guard wrote == data.count else { return .unresponsive("write") }
        guard let line = readLine(fd), let r = try? JSONDecoder().decode(HelperResponse.self, from: line) else {
            return .unresponsive("no reply within \(timeout)s")
        }
        return .ok(r)
    }

    /// The reply, or nil for any failure.
    static func send(_ request: HelperRequest, dir: URL, timeout: Double = 10) -> HelperResponse? {
        if case .ok(let r) = call(request, dir: dir, timeout: timeout) { return r }
        return nil
    }

    static func readLine(_ fd: Int32, max: Int = 1 << 20) -> Data? {
        var buf = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while buf.count < max {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            buf.append(contentsOf: chunk[0..<n])
            if let nl = buf.firstIndex(of: 0x0A) { return buf.prefix(upTo: nl) }
        }
        return buf.isEmpty ? nil : buf
    }
}

/// The helper side. Each client gets a thread of its own, so a slow client
/// never holds up the others. `status` is answered on that thread from a
/// snapshot the helper keeps current; everything else is handed to the main
/// queue, where the helper's state lives. The reply closure may be called
/// later (finalize waits for the movie file).
///
/// Only a peer running as this user AND from this same executable is
/// served: the helper's Screen Recording and Accessibility grants are not
/// lent to other processes.
final class SocketServer {
    typealias Handler = (HelperRequest, @escaping (HelperResponse) -> Void) -> Void

    private let handler: Handler
    private let snapshot: () -> HelperResponse
    private var listenFD: Int32 = -1

    init(snapshot: @escaping () -> HelperResponse, handler: @escaping Handler) {
        self.snapshot = snapshot
        self.handler = handler
    }

    /// Binds `helper.sock` in the current directory (the session's).
    func start() throws {
        unlink(ControlSocket.name)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in ControlSocket.name.utf8.enumerated() { raw[i] = b }
        }
        // Created owner-only, not chmod-ed afterwards: no moment when another
        // user could connect.
        let mask = umask(0o077)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
        }
        umask(mask)
        guard ok, listen(fd, 16) == 0 else {
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        listenFD = fd
        let thread = Thread { [weak self] in self?.acceptLoop() }
        thread.name = "control-socket"
        thread.start()
    }

    private func acceptLoop() {
        while true {
            let client = accept(listenFD, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            let t = Thread { [weak self] in self?.serve(client) }
            t.name = "control-client"
            t.start()
        }
    }

    private func serve(_ client: Int32) {
        var nosig: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        guard Self.trustedPeer(client) else {
            return Self.reply(client, HelperResponse(ok: false, error: "refused: not this user's agentic-screens"))
        }
        guard let line = ControlSocket.readLine(client),
              let request = try? JSONDecoder().decode(HelperRequest.self, from: line) else {
            return Self.reply(client, HelperResponse(ok: false, error: "unreadable request"))
        }
        if request.cmd == .status { return Self.reply(client, snapshot()) }
        DispatchQueue.main.async { [handler] in
            handler(request) { response in Self.reply(client, response) }
        }
    }

    /// Same uid, and the peer process runs this very executable.
    private static func trustedPeer(_ fd: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { return false }
        var pid: pid_t = 0
        var len = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) == 0, let path = ProcessIdentity.path(pid) else { return false }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path == executablePath
    }

    private static func reply(_ fd: Int32, _ response: HelperResponse) {
        if var data = try? JSONEncoder().encode(response) {
            data.append(0x0A)
            _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        }
        close(fd)
    }

    func stop() {
        if listenFD >= 0 { close(listenFD) }
        unlink(ControlSocket.name)
    }
}
