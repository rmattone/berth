import Foundation

/// Runs command line tools. GUI apps get a minimal PATH, so we extend it
/// with the usual Homebrew and Docker locations.
enum Shell {
    static let searchPath: String = {
        let home = NSHomeDirectory()
        return [
            "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
            "\(home)/.docker/bin", "\(home)/.orbstack/bin",
            "/Applications/Docker.app/Contents/Resources/bin",
        ].joined(separator: ":")
    }()

    struct Result {
        let status: Int32
        let output: String
    }

    /// Runs `executable` (absolute path, or a name looked up in `searchPath`).
    @discardableResult
    static func run(_ executable: String, _ arguments: [String]) -> Result {
        let process = Process()
        if executable.hasPrefix("/") {
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [executable] + arguments
        }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath
        env["LC_ALL"] = nil
        env["LC_NUMERIC"] = "C"     // "0.2", not "0,2"
        env["LC_CTYPE"] = "UTF-8"   // keep accented folder names readable
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return Result(status: -1, output: "")
        }
        // Read before waiting, otherwise a full pipe buffer deadlocks.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Result(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }
}
