import AppKit
import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

extension Framework {
    struct Style {
        let monogram: String
        let top: Color
        let bottom: Color
    }

    var style: Style {
        func s(_ m: String, _ a: UInt32, _ b: UInt32) -> Style { Style(monogram: m, top: Color(hex: a), bottom: Color(hex: b)) }
        switch self {
        case .vite: return s("V", 0xA78BFA, 0x7C3AED)
        case .next: return s("N", 0x52525B, 0x09090B)
        case .nuxt: return s("Nu", 0x34D399, 0x059669)
        case .astro: return s("A", 0xFB923C, 0xC2410C)
        case .remix: return s("R", 0x52525B, 0x18181B)
        case .angular: return s("A", 0xF43F5E, 0xBE123C)
        case .nest: return s("N", 0xF87171, 0xDC2626)
        case .storybook: return s("S", 0xF472B6, 0xDB2777)
        case .expo: return s("E", 0x52525B, 0x000000)
        case .webpack: return s("W", 0x60A5FA, 0x2563EB)
        case .node: return s("JS", 0x4ADE80, 0x15803D)
        case .bun: return s("B", 0xFBBF24, 0xB45309)
        case .deno: return s("D", 0x52525B, 0x18181B)
        case .laravel: return s("L", 0xFF6B5E, 0xE3342F)
        case .php: return s("P", 0x9497D6, 0x5B5FA8)
        case .django: return s("Dj", 0x22C55E, 0x0C4B33)
        case .fastapi: return s("F", 0x2DD4BF, 0x0F766E)
        case .flask: return s("F", 0x71717A, 0x3F3F46)
        case .python: return s("Py", 0x60A5FA, 0x1D4ED8)
        case .rails: return s("R", 0xF87171, 0xB91C1C)
        case .ruby: return s("Rb", 0xF87171, 0x991B1B)
        case .go: return s("Go", 0x67E8F9, 0x0891B2)
        case .java: return s("J", 0xFDBA74, 0xEA580C)
        case .dotnet: return s("N", 0xA78BFA, 0x5B21B6)
        case .postgres: return s("Pg", 0x60A5FA, 0x1E40AF)
        case .mysql: return s("My", 0x38BDF8, 0x0369A1)
        case .redis: return s("R", 0xF87171, 0xDC2626)
        case .mongo: return s("M", 0x4ADE80, 0x166534)
        case .nginx: return s("Nx", 0x4ADE80, 0x15803D)
        case .docker: return s("D", 0x60A5FA, 0x2563EB)
        case .unknown: return s("?", 0x94A3B8, 0x475569)
        }
    }

    /// Databases and caches don't speak HTTP, so no "open in browser" for them.
    var isHTTP: Bool {
        switch self {
        case .postgres, .mysql, .redis, .mongo: return false
        default: return true
        }
    }
}

enum Format {
    static func duration(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        if s < 60 { return "\(s)s" }
        let m = s / 60
        if m < 60 { return "\(m)m" }
        let h = m / 60
        if h < 24 { return m % 60 == 0 ? "\(h)h" : "\(h)h \(m % 60)m" }
        return h % 24 == 0 ? "\(h / 24)d" : "\(h / 24)d \(h % 24)h"
    }

    /// "Up 17 minutes" -> "17m", "Up About an hour" -> "1h", "Up 3 days (healthy)" -> "3d".
    static func dockerUptime(_ status: String) -> String {
        var s = status.replacingOccurrences(of: "Up ", with: "")
        if let paren = s.firstIndex(of: "(") { s = String(s[..<paren]) }
        s = s.trimmingCharacters(in: .whitespaces)
        let lower = s.lowercased()
        if lower.hasPrefix("less than") { return "<1s" }
        if lower.hasPrefix("about a minute") { return "1m" }
        if lower.hasPrefix("about an hour") { return "1h" }
        let units = [("second", "s"), ("minute", "m"), ("hour", "h"), ("day", "d"), ("week", "w"), ("month", "mo"), ("year", "y")]
        let parts = s.split(separator: " ")
        if parts.count >= 2, let n = Int(parts[0]),
           let unit = units.first(where: { parts[1].lowercased().hasPrefix($0.0) }) {
            return "\(n)\(unit.1)"
        }
        return s
    }

    static func memory(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_048_576
        if mb < 1024 { return "\(Int(mb.rounded())) MB" }
        return String(format: "%.1f GB", mb / 1024)
    }
}

// MARK: Tiles

struct FrameworkTile: View {
    let port: ListeningPort

    var body: some View {
        let style = port.framework.style
        let mono = port.framework == .unknown ? String(port.processName.prefix(1)).uppercased() : style.monogram
        let top = port.kind == .system ? Color(hex: 0xA1A1AA) : style.top
        let bottom = port.kind == .system ? Color(hex: 0x52525B) : style.bottom

        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
            .overlay {
                Text(mono)
                    .font(.system(size: mono.count > 1 ? 11 : 14, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.25), radius: 0.5, y: 0.5)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
            }
            .overlay(alignment: .bottomTrailing) {
                if port.kind == .docker {
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 14, height: 14)
                        .background(Circle().fill(Color(hex: 0x2496ED)))
                        .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                        .offset(x: 4, y: 4)
                }
            }
            .frame(width: 32, height: 32)
            .shadow(color: bottom.opacity(0.35), radius: 3, y: 1.5)
    }
}

// MARK: Button styles

/// Small round icon button with a hover highlight.
struct IconButtonStyle: ButtonStyle {
    var hoverTint: Color = .primary
    var restStyle: HierarchicalShapeStyle = .secondary

    func makeBody(configuration: Configuration) -> some View {
        IconButtonBody(configuration: configuration, hoverTint: hoverTint, restStyle: restStyle)
    }

    private struct IconButtonBody: View {
        let configuration: Configuration
        let hoverTint: Color
        let restStyle: HierarchicalShapeStyle
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(hovering ? AnyShapeStyle(hoverTint) : AnyShapeStyle(restStyle))
                .frame(width: 24, height: 24)
                .background(Circle().fill(hovering ? hoverTint.opacity(0.14) : .clear))
                .scaleEffect(configuration.isPressed ? 0.9 : 1)
                .contentShape(Circle())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

/// Tinted capsule button, used for "Stop all" and confirmations.
struct CapsuleButtonStyle: ButtonStyle {
    var tint: Color = .red
    var prominent = false
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        CapsuleBody(configuration: configuration, tint: tint, prominent: prominent, compact: compact)
    }

    private struct CapsuleBody: View {
        let configuration: Configuration
        let tint: Color
        let prominent: Bool
        let compact: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: compact ? 10.5 : 12, weight: .semibold))
                .foregroundStyle(prominent ? .white : tint)
                .padding(.horizontal, compact ? 8 : 11)
                .padding(.vertical, compact ? 2.5 : 5)
                .background(Capsule().fill(prominent ? tint : tint.opacity(hovering ? 0.2 : 0.12)))
                .opacity(isEnabled ? 1 : 0.4)
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

// MARK: Menu bar icon

@MainActor
enum MenuBarIcon {
    /// MenuBarExtra labels drop images inside Text, so render symbol + count into one template image.
    /// `waiting`: agent sessions blocked on you, shown as a raised hand.
    static func image(count: Int, waiting: Int = 0) -> NSImage {
        let content = HStack(spacing: 3) {
            Image(systemName: count > 0 ? "bolt.horizontal.fill" : "bolt.horizontal")
                .font(.system(size: 13, weight: .semibold))
            if count > 0 {
                Text(verbatim: "\(count)")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
            }
            if waiting > 0 {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.leading, 2)
            }
        }
        .foregroundStyle(.black)
        .padding(.horizontal, 1)

        let renderer = ImageRenderer(content: content)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage(systemSymbolName: "bolt.horizontal", accessibilityDescription: nil)!
        image.isTemplate = true
        return image
    }
}
