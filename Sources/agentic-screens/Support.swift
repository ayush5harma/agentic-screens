import AgenticScreensCore
import Foundation

/// Thrown to end the command with an exit status; main prints nothing more.
struct Exit: Error {
    let code: ExitCode
}

/// The prefix of every message on stderr: `agentic-screens`, or the name the
/// agent-screen shim asks for, so its output reads like the original's.
let progName: String = {
    let v = ProcessInfo.processInfo.environment["AGENTIC_SCREENS_PROG"] ?? ""
    return v.isEmpty ? "agentic-screens" : v
}()

func say(_ message: String) {
    FileHandle.standardError.write(Data("\(progName): \(message)\n".utf8))
}

/// The usage line, unprefixed as agent-screen prints it; exit 2.
func usageExit() -> Exit {
    FileHandle.standardError.write(Data((CLI.usage + "\n").utf8))
    return Exit(code: .usage)
}

/// The session variable to name in messages: the shim's callers know
/// agent-screen's.
var sessionVariable: String { progName == "agent-screen" ? "AGENT_SCREEN_SESSION" : "AGENTIC_SCREENS_SESSION" }

func fail(_ message: String, _ code: ExitCode = .failed) -> Exit {
    say(message)
    return Exit(code: code)
}

func out(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

func now() -> Int { Int(Date().timeIntervalSince1970) }

/// Settings read from the environment. Every knob is documented in docs/REFERENCE.md.
enum Env {
    static var all: [String: String] { ProcessInfo.processInfo.environment }

    static func string(_ key: String) -> String? {
        guard let v = all[key], !v.isEmpty else { return nil }
        return v
    }

    static func int(_ key: String, _ fallback: Int) -> Int { string(key).flatMap(Int.init) ?? fallback }
    static func double(_ key: String, _ fallback: Double) -> Double { string(key).flatMap(Double.init) ?? fallback }

    static var stateRoot: URL {
        if let d = string("AGENTIC_SCREENS_STATE_DIR") { return URL(fileURLWithPath: d, isDirectory: true) }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/state/agentic-screens", isDirectory: true)
    }

    /// AGENTIC_SCREENS_SESSION, else agent-screen's AGENT_SCREEN_SESSION.
    static var session: String? { string("AGENTIC_SCREENS_SESSION") ?? string("AGENT_SCREEN_SESSION") }

    static var recordDefault: Bool { string("AGENTIC_SCREENS_RECORD") != "0" }
    static var fps: Int { max(1, min(60, int("AGENTIC_SCREENS_FPS", 5))) }
    static var notify: Bool { string("AGENTIC_SCREENS_NOTIFY") != "0" }
    static var hub: String { HubPolicy.endpoint(setting: all["AGENTIC_SCREENS_HUB"]) ?? "off" }
    static var tabWait: Double { double("AGENTIC_SCREENS_TAB_WAIT", 15) }
    static var lockWait: Double { double("AGENTIC_SCREENS_LOCK_WAIT", 60) }
    static var helperWait: Double { double("AGENTIC_SCREENS_HELPER_WAIT", 15) }
    static var poll: Double { double("AGENTIC_SCREENS_POLL", 2) }
    /// How long a finalize (stop, join segments, move into place) may take
    /// before anything stronger than a request is used.
    static var finalizeWait: Double { double("AGENTIC_SCREENS_FINALIZE_WAIT", 120) }
    /// The owner's terminal, activated after detach when the app recorded
    /// at attach is missing or is Safari itself.
    static var fallbackFront: String { string("AGENTIC_SCREENS_FALLBACK_FRONT") ?? "com.apple.Terminal" }
    /// The owner's display for the PiP and attach; the main display if unset.
    static var ownerDisplay: UInt32? { string("AGENTIC_SCREENS_OWNER_DISPLAY").flatMap(UInt32.init) }
    /// `caller` (default): the helper runs under the calling terminal's
    /// Screen Recording and Accessibility grants. `self`: the helper is its
    /// own responsible process, so the grants are AgenticScreens.app's.
    static var responsibleSelf: Bool { string("AGENTIC_SCREENS_RESPONSIBLE") == "self" }

    /// Who the helper's Screen Recording and Accessibility grants belong to.
    static var grantee: String {
        responsibleSelf ? "AgenticScreens.app" : "the terminal app that runs agentic-screens"
    }

    static var recordings: RecordingsLocation.Resolved {
        let paths = try? String(contentsOfFile: RecordingsLocation.pathsEnvFile, encoding: .utf8)
        return RecordingsLocation.resolve(env: all, pathsEnvContents: paths, home: NSHomeDirectory())
    }
}

/// The real path of this executable (through any symlink on PATH), which the
/// helper and the selftest's sub-commands are started from.
let executablePath: String = {
    var size: UInt32 = 0
    _NSGetExecutablePath(nil, &size)
    var buf = [CChar](repeating: 0, count: Int(size) + 1)
    _NSGetExecutablePath(&buf, &size)
    let path = String(cString: buf)
    return (try? FileManager.default.destinationOfSymbolicLink(atPath: path)).map {
        URL(fileURLWithPath: $0, relativeTo: URL(fileURLWithPath: path).deletingLastPathComponent()).path
    } ?? URL(fileURLWithPath: path).resolvingSymlinksInPath().path
}()

struct ProcessResult {
    let status: Int32
    let stdout: String
    let stderr: String
    var ok: Bool { status == 0 }
}

/// Run a program to completion, capturing both streams; killed after
/// `timeout` seconds (status 124), since macOS ships no timeout(1).
@discardableResult
func runProcess(_ path: String, _ args: [String], timeout: Double = 30, env: [String: String]? = nil) -> ProcessResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    if let env { p.environment = env }
    let o = Pipe(), e = Pipe()
    p.standardOutput = o
    p.standardError = e
    p.standardInput = FileHandle.nullDevice
    var outData = Data(), errData = Data()
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global().async { outData = o.fileHandleForReading.readDataToEndOfFile(); group.leave() }
    group.enter()
    DispatchQueue.global().async { errData = e.fileHandleForReading.readDataToEndOfFile(); group.leave() }
    do { try p.run() } catch {
        return ProcessResult(status: 127, stdout: "", stderr: "\(error)")
    }
    let deadline = Date().addingTimeInterval(timeout)
    while p.isRunning && Date() < deadline { usleep(20_000) }
    var status: Int32
    if p.isRunning {
        p.terminate()
        p.waitUntilExit()
        status = 124
    } else {
        status = p.terminationStatus
    }
    group.wait()
    let trim = { (d: Data) in String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    return ProcessResult(status: status, stdout: trim(outData), stderr: trim(errData))
}

/// osascript with the script on -e and the values as argv, never spliced
/// into the source (a quote in a URL would end the string).
@discardableResult
func osa(_ script: String, _ args: [String] = [], timeout: Double = 30) -> ProcessResult {
    runProcess("/usr/bin/osascript", ["-e", script] + args, timeout: timeout)
}

func isAlive(_ pid: Int32?) -> Bool {
    guard let pid, pid > 0 else { return false }
    return kill(pid, 0) == 0 || errno == EPERM
}
