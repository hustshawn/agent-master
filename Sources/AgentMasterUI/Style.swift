import SwiftUI
import AgentMasterCore

extension Color {
    public init(hex: String) {
        let rgb = Theme.rgb(hex) ?? (r: 0, g: 0, b: 0)
        self.init(.sRGB, red: Double(rgb.r) / 255, green: Double(rgb.g) / 255, blue: Double(rgb.b) / 255)
    }
}

public enum Palette {
    // Keep the color dynamic when AppKit draws the source text and line numbers, too.
    private static func adaptive(_ light: String, _ dark: String) -> Color {
        let day = NSColor(Color(hex: light)), night = NSColor(Color(hex: dark))
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? night : day
        })
    }

    public static let bg = adaptive("#FFFFFF", Theme.bg)
    public static let panel = adaptive("#F4F6F9", "#24262B")
    static let overlay = adaptive("#162338", "#FFFFFF")
    public static let rule = overlay.opacity(0.11)
    public static let text = adaptive("#1C2533", "#EFF1F5")
    public static let muted = adaptive("#505D70", "#A3ABB6")
    public static let faint = adaptive("#606D80", "#9099A6")
    public static let accent = adaptive("#145EBA", "#82BAFF")
    public static let selection = adaptive("#DDEBFF", "#304766")
    static let selectedSubtitle = adaptive("#345582", "#C6DAF5")
    public static let teal = adaptive("#126F6A", Theme.teal)
    public static let success = adaptive("#19713A", Theme.success)
    public static let error = adaptive("#B42346", Theme.error)
    public static let warning = adaptive("#955500", Theme.warning)
    public static let diffAddBg = adaptive("#E1F6E8", Theme.diffAddBg)
    public static let diffAddFg = adaptive("#155F35", Theme.diffAddFg)
    public static let diffDelBg = adaptive("#FFE8EB", Theme.diffDelBg)
    public static let diffDelFg = adaptive("#A02138", "#FF9292")
}

public enum MuseFont {
    public static let body = Font.system(size: 13, design: .monospaced)
    public static let small = Font.system(size: 11, design: .monospaced)
    public static let heading = Font.system(size: 11, weight: .bold, design: .monospaced)
    public static let rowTitle = Font.system(size: 14, weight: .medium)
    public static let rowSubtitle = Font.system(size: 12)
    public static let groupHeading = Font.system(size: 12, weight: .bold, design: .monospaced)
    public static let groupTitle = Font.system(size: 15, weight: .bold)
}

public struct HairLine: View {
    let color: Color

    public init(color: Color = Palette.rule) {
        self.color = color
    }

    public var body: some View {
        Rectangle().fill(color).frame(height: 1)
    }
}

public struct EmptyHint: View {
    let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Palette.muted)
    }
}

/// Toolbar-like buttons: at least `size`×`size` to click, with a soft background on hover and while pressed.
public struct IconButtonStyle: ButtonStyle {
    let size: CGFloat

    public init(size: CGFloat = 28) {
        self.size = size
    }

    public func makeBody(configuration: Configuration) -> some View {
        HoverBackground(pressed: configuration.isPressed, cornerRadius: 6) {
            configuration.label
                .padding(.horizontal, 6)
                .frame(minWidth: size, minHeight: size)
        }
    }
}

/// A small outlined text button, for actions inside a panel (Summarize, Copy…).
public struct OutlineButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        HoverBackground(pressed: configuration.isPressed, cornerRadius: 6) {
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.text)
                .padding(.horizontal, 10)
                .frame(minHeight: 30)
                .background(RoundedRectangle(cornerRadius: 6).fill(Palette.overlay.opacity(0.055)))
        }
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.rule, lineWidth: 1))
    }
}

private struct HoverBackground<Content: View>: View {
    let pressed: Bool
    let cornerRadius: CGFloat
    @ViewBuilder let content: Content
    @State private var hovering = false

    var body: some View {
        content
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: cornerRadius)
                .fill(Palette.overlay.opacity(pressed ? 0.14 : hovering ? 0.08 : 0)))
            .onHover { hovering = $0 }
    }
}
