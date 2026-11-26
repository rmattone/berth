import Darwin
import Foundation

enum ProcessKiller {
    /// Stops whatever holds the port. Returns an error message, or nil on success.
    static func stop(_ port: ListeningPort, force: Bool = false) -> String? {
        if port.kind == .docker, let id = port.container?.id {
            let r = Shell.run("docker", ["stop", id])
            return r.status == 0 ? nil : "docker stop failed (status \(r.status))"
        }
        return terminate(pid: port.pid, force: force)
    }

    /// SIGTERM (like Ctrl+C), wait up to 2s, then SIGKILL.
    static func terminate(pid: Int32, force: Bool = false) -> String? {
        guard pid > 1, pid != getpid() else { return "Refusing to kill pid \(pid)" }
        if kill(pid, force ? SIGKILL : SIGTERM) != 0 {
            switch errno {
            case ESRCH: return nil // already gone
            case EPERM: return "Permission denied (process owned by another user)"
            default: return String(cString: strerror(errno))
            }
        }
        if waitForExit(pid, seconds: 2) { return nil }
        kill(pid, SIGKILL)
        if waitForExit(pid, seconds: 1) { return nil }
        return "Process \(pid) did not exit"
    }

    private static func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    private static func waitForExit(_ pid: Int32, seconds: Double) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if !isAlive(pid) { return true }
            usleep(100_000)
        }
        return !isAlive(pid)
    }
}
