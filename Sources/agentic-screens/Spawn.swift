import Darwin
import Foundation

/// Start the helper detached: a session of its own (a Ctrl-C in the agent's
/// shell does not reach it), stdin from /dev/null and both output streams to
/// its log, and no other inherited descriptor (an agent reading `up`'s
/// output through a pipe would otherwise wait for the helper to exit).
///
/// With `disclaim`, the helper is its own "responsible process" for privacy
/// checks, so Screen Recording and Accessibility are looked up for
/// AgenticScreens.app rather than for the terminal that ran `up`.
func spawnDetached(_ path: String, _ args: [String], cwd: String, log: String, disclaim: Bool) throws -> pid_t {
    var fa: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&fa)
    defer { posix_spawn_file_actions_destroy(&fa) }
    posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&fa, 1, log, O_WRONLY | O_CREAT | O_APPEND, 0o600)
    posix_spawn_file_actions_adddup2(&fa, 1, 2)
    posix_spawn_file_actions_addchdir_np(&fa, cwd)

    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    var all = sigset_t()
    sigfillset(&all)
    posix_spawnattr_setsigdefault(&attr, &all)
    var none = sigset_t()
    sigemptyset(&none)
    posix_spawnattr_setsigmask(&attr, &none)

    if disclaim {
        typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") else {
            throw POSIXError(.ENOTSUP)
        }
        _ = unsafeBitCast(sym, to: Disclaim.self)(&attr, 1)
    }

    let argv = ([path] + args).map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    var pid: pid_t = 0
    let rc = posix_spawn(&pid, path, &fa, &attr, argv, environ)
    guard rc == 0 else { throw POSIXError(POSIXErrorCode(rawValue: rc) ?? .EIO) }
    return pid
}
