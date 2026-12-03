import Darwin
import Foundation

/// A pid alone names whatever process holds that number now: after a crash
/// or a reboot it can be anyone's. These checks pin a recorded helper pid to
/// the process that was started, by its kernel start time and executable.
enum ProcessIdentity {
    /// The process's start time in microseconds since the epoch, or nil when
    /// there is no such process or it is a zombie.
    static func startTime(_ pid: pid_t) -> UInt64? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != UInt32(SZOMB) else { return nil }
        return UInt64(info.pbi_start_tvsec) * 1_000_000 + UInt64(info.pbi_start_tvusec)
    }

    static func path(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return String(cString: buf)
    }

    /// True while `pid` is still the agentic-screens process that started at
    /// `start`. Only then may it be signalled.
    static func isHelper(pid: pid_t?, start: UInt64?) -> Bool {
        guard let pid, let start, startTime(pid) == start, let p = path(pid) else { return false }
        return URL(fileURLWithPath: p).lastPathComponent == URL(fileURLWithPath: executablePath).lastPathComponent
    }

    /// Collect a child that has exited, so it stops looking alive.
    static func reap(_ pid: pid_t) {
        var status: Int32 = 0
        _ = waitpid(pid, &status, WNOHANG)
    }
}
