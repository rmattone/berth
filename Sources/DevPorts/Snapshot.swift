import AppKit
import SwiftUI

/// `DevPorts --snapshot out.png [--dark]` renders the menu panel to a PNG (for design work).
@MainActor
enum Snapshot {
    static func run(path: String, dark: Bool, hover: Bool) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)

        let store = PortStore()
        Task { @MainActor in
            await store.refresh()
            let view = MenuView(store: store, previewHoverFirstRow: hover)
                .background(Color(nsColor: .windowBackgroundColor))
            let host = NSHostingView(rootView: view)
            host.frame.size = host.fittingSize
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(600))
            host.layoutSubtreeIfNeeded()

            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { exit(1) }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            exit(0)
        }
        app.run()
    }
}
