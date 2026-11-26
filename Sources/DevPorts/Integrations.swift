import AppKit
import CoreImage.CIFilterBuiltins
import Darwin

/// Installed editor and terminal, picked by priority.
struct ExternalApp {
    let name: String
    let url: URL
    var icon: NSImage { NSWorkspace.shared.icon(forFile: url.path) }

    private static func find(_ candidates: [(String, String)]) -> ExternalApp? {
        for (bundleID, name) in candidates {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                return ExternalApp(name: name, url: url)
            }
        }
        return nil
    }

    static let editor: ExternalApp? = find([
        ("com.todesktop.230313mzl4w4u92", "Cursor"),
        ("com.microsoft.VSCode", "VS Code"),
        ("com.exafunction.windsurf", "Windsurf"),
        ("dev.zed.Zed", "Zed"),
        ("com.jetbrains.PhpStorm", "PhpStorm"),
        ("com.jetbrains.WebStorm", "WebStorm"),
        ("com.jetbrains.pycharm", "PyCharm"),
        ("com.sublimetext.4", "Sublime Text"),
    ])

    static let terminal: ExternalApp? = find([
        ("com.mitchellh.ghostty", "Ghostty"),
        ("com.googlecode.iterm2", "iTerm"),
        ("dev.warp.Warp-Stable", "Warp"),
        ("com.apple.Terminal", "Terminal"),
    ])

    func open(_ path: String) {
        NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: url,
                                configuration: NSWorkspace.OpenConfiguration())
    }
}

enum Actions {
    static func openInBrowser(_ port: ListeningPort) {
        if let url = port.localURL { NSWorkspace.shared.open(url) }
    }

    static func revealInFinder(_ path: String) {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

enum LAN {
    /// First non loopback IPv4 address, preferring en0 (usually Wi-Fi).
    static func ipv4() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var found: [(iface: String, ip: String)] = []
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard let addr = ptr.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            found.append((String(cString: ptr.pointee.ifa_name), ip))
        }
        return found.first { $0.iface == "en0" }?.ip
            ?? found.first { $0.iface.hasPrefix("en") }?.ip
            ?? found.first?.ip
    }

    static func url(for port: Int) -> String? {
        ipv4().map { "http://\($0):\(port)" }
    }

    static func qrCode(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
