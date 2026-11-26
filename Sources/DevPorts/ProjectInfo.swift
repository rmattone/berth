import Foundation

/// What kind of server is behind a port, guessed from the command line or Docker image.
enum Framework: String, Sendable {
    case vite = "Vite", next = "Next.js", nuxt = "Nuxt", astro = "Astro", remix = "Remix"
    case angular = "Angular", nest = "NestJS", storybook = "Storybook", expo = "Expo"
    case webpack = "Webpack", node = "Node", bun = "Bun", deno = "Deno"
    case laravel = "Laravel", php = "PHP"
    case django = "Django", fastapi = "FastAPI", flask = "Flask", python = "Python"
    case rails = "Rails", ruby = "Ruby", go = "Go", java = "Java", dotnet = ".NET"
    case postgres = "Postgres", mysql = "MySQL", redis = "Redis", mongo = "MongoDB"
    case nginx = "nginx", docker = "Docker", unknown = ""

    static func detect(name: String, command: String) -> Framework {
        let c = command.lowercased()
        let n = name.lowercased()
        func has(_ s: String) -> Bool { c.contains(s) }

        if has("/vite") || has(" vite") { return .vite }
        if has("next-server") || has("/next/") || has("next dev") || has("next start") || n == "next-server" { return .next }
        if has("nuxt") { return .nuxt }
        if has("astro") { return .astro }
        if has("remix") { return .remix }
        if has("ng serve") || has("@angular") { return .angular }
        if has("@nestjs") || has("nest start") { return .nest }
        if has("storybook") { return .storybook }
        if has("expo") { return .expo }
        if has("webpack") { return .webpack }
        if has("laravel") || has("artisan") { return .laravel }
        if has("manage.py") { return .django }
        if has("uvicorn") || has("fastapi") { return .fastapi }
        if has("flask") { return .flask }
        if has("rails") || has("puma") { return .rails }

        if n.hasPrefix("node") { return .node }
        if n == "bun" { return .bun }
        if n == "deno" { return .deno }
        if n.hasPrefix("php") { return .php }
        if n.hasPrefix("python") { return .python }
        if n.hasPrefix("ruby") { return .ruby }
        if n == "go" || n == "air" { return .go }
        if n == "java" { return .java }
        if n == "dotnet" { return .dotnet }
        if n == "postgres" { return .postgres }
        if n == "mysqld" { return .mysql }
        if n == "redis-server" { return .redis }
        if n == "mongod" { return .mongo }
        if n == "nginx" { return .nginx }
        return .unknown
    }

    static func detect(image: String) -> Framework {
        let i = image.lowercased()
        if i.contains("postgres") || i.contains("pgvector") || i.contains("postgis") || i.contains("timescale") { return .postgres }
        if i.contains("mysql") || i.contains("mariadb") { return .mysql }
        if i.contains("redis") || i.contains("valkey") { return .redis }
        if i.contains("mongo") { return .mongo }
        if i.contains("nginx") { return .nginx }
        return .docker
    }
}

enum ProjectInfo {
    private static let markers = [
        "package.json", "composer.json", "artisan", "pyproject.toml", "requirements.txt",
        "manage.py", "Gemfile", "go.mod", "Cargo.toml", "pom.xml", "build.gradle",
        "deno.json", ".git",
    ]

    /// Nearest folder (from `cwd` up to, not including, home) that looks like a project.
    static func root(for cwd: String) -> String? {
        let home = NSHomeDirectory()
        guard cwd.hasPrefix(home + "/") else { return nil }
        let fm = FileManager.default
        var dir = URL(fileURLWithPath: cwd)
        while dir.path.count > home.count {
            if markers.contains(where: { fm.fileExists(atPath: dir.appendingPathComponent($0).path) }) {
                return dir.path
            }
            dir.deleteLastPathComponent()
        }
        return nil
    }

    /// The project a checkout belongs to, as (key, display name).
    ///
    /// Git worktrees are folded into their main repository. When the main checkout and
    /// a worktree sit side by side (`acme/code`, `acme/feature-x`), the shared
    /// parent folder is the project, since the checkout folder name ("code") says nothing.
    static func gitGroup(for path: String) -> (key: String, name: String)? {
        guard let root = gitRoot(from: path) else { return nil }
        let fm = FileManager.default
        let gitPath = root + "/.git"
        var isDir: ObjCBool = false
        fm.fileExists(atPath: gitPath, isDirectory: &isDir)

        var mainRoot = root
        var worktrees: [String] = []
        if !isDir.boolValue {
            // Worktree: "gitdir: <main>/.git/worktrees/<name>"
            if let gitdir = readGitdir(gitPath), let r = gitdir.range(of: "/.git/worktrees/") {
                mainRoot = String(gitdir[..<r.lowerBound])
            }
            worktrees = [root]
        } else {
            // Main checkout: each worktree has a "gitdir" file pointing at "<worktree>/.git".
            let dir = gitPath + "/worktrees"
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                if let target = try? String(contentsOfFile: "\(dir)/\(name)/gitdir", encoding: .utf8) {
                    let wt = (target.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).deletingLastPathComponent
                    worktrees.append(wt)
                }
            }
        }

        let parent = (mainRoot as NSString).deletingLastPathComponent
        let siblings = worktrees.contains { ($0 as NSString).deletingLastPathComponent == parent }
        if siblings && parent != NSHomeDirectory() && parent != "/" {
            return (parent, (parent as NSString).lastPathComponent)
        }
        return (mainRoot, (mainRoot as NSString).lastPathComponent)
    }

    private static func gitRoot(from path: String) -> String? {
        let home = NSHomeDirectory()
        var dir = URL(fileURLWithPath: path)
        while dir.path.count > home.count {
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path) { return dir.path }
            dir.deleteLastPathComponent()
        }
        return nil
    }

    private static func readGitdir(_ file: String) -> String? {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8),
              let line = text.split(separator: "\n").first, line.hasPrefix("gitdir: ") else { return nil }
        let target = String(line.dropFirst(8))
        if target.hasPrefix("/") { return target }
        return ((file as NSString).deletingLastPathComponent as NSString).appendingPathComponent(target)
    }

    /// Current branch (or short sha when detached), read straight from `.git/HEAD`.
    static func gitBranch(for path: String) -> String? {
        let home = NSHomeDirectory()
        let fm = FileManager.default
        var dir = URL(fileURLWithPath: path)
        while dir.path.count >= home.count && dir.path != "/" {
            let git = dir.appendingPathComponent(".git")
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: git.path, isDirectory: &isDir) {
                var gitDir = git
                if !isDir.boolValue {
                    // Worktrees and submodules: ".git" is a file with "gitdir: <path>".
                    guard let text = try? String(contentsOf: git, encoding: .utf8),
                          let line = text.split(separator: "\n").first, line.hasPrefix("gitdir: ") else { return nil }
                    let target = String(line.dropFirst(8))
                    gitDir = target.hasPrefix("/") ? URL(fileURLWithPath: target) : dir.appendingPathComponent(target)
                }
                guard let head = try? String(contentsOf: gitDir.appendingPathComponent("HEAD"), encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
                if head.hasPrefix("ref: refs/heads/") { return String(head.dropFirst(16)) }
                return String(head.prefix(7))
            }
            dir.deleteLastPathComponent()
        }
        return nil
    }
}
