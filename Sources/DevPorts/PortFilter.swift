import Foundation

/// Decides which listening sockets are dev servers. Everything else (AirPlay,
/// Spotify, IDE helpers...) is `.system` and hidden by default.
enum PortFilter {
    /// Process names that are almost always dev servers or local dev services.
    static let devRuntimes: Set<String> = [
        "node", "bun", "deno", "php", "php-fpm", "ruby", "puma", "rails", "java",
        "go", "air", "uvicorn", "gunicorn", "dotnet", "beam.smp", "elixir",
        "postgres", "mysqld", "redis-server", "mongod", "caddy", "nginx", "httpd",
    ]

    /// Prefixes for versioned names like "python3.12", "php8.3", "node22".
    static let devPrefixes = ["python", "php", "node", "ruby"]

    static let dockerMarkers = ["docker", "vpnkit", "orbstack"]

    /// Ports from here up are the ephemeral range, used by app and IDE helpers.
    static let ephemeralStart = 49152

    static func classify(name: String, port: Int, cwd: String) -> PortKind {
        let lower = name.lowercased()
        if dockerMarkers.contains(where: lower.contains) { return .docker }
        guard port < ephemeralStart else { return .system }
        if devRuntimes.contains(lower) || devPrefixes.contains(where: lower.hasPrefix) {
            return .dev
        }
        let home = NSHomeDirectory()
        if cwd.hasPrefix(home + "/") && !cwd.hasPrefix(home + "/Library") {
            return .dev
        }
        return .system
    }
}
