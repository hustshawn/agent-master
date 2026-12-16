import AppKit
import SwiftTerm
import AgentMasterCore

extension NSColor {
    public convenience init(hex: String) {
        let rgb = Theme.rgb(hex) ?? (r: 0, g: 0, b: 0)
        self.init(srgbRed: CGFloat(rgb.r) / 255, green: CGFloat(rgb.g) / 255, blue: CGFloat(rgb.b) / 255, alpha: 1)
    }
}

public enum TerminalPalette {
    private static let lightANSI = [
        "#24292F", "#B31C36", "#166B3B", "#885500", "#145EBA", "#7841AE", "#006B73", "#505D70",
        "#667181", "#CA2449", "#157B47", "#996000", "#006CD0", "#9042C2", "#00777D", "#FFFFFF",
    ]

    static func ansiColors(dark: Bool) -> [SwiftTerm.Color] {
        (dark ? Theme.ansi : lightANSI).map { hex in
            let rgb = Theme.rgb(hex) ?? (r: 0, g: 0, b: 0)
            return SwiftTerm.Color(red8: UInt16(rgb.r), green8: UInt16(rgb.g), blue8: UInt16(rgb.b))
        }
    }

    @MainActor
    public static func apply(to view: TerminalView, appearance: NSAppearance) {
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        view.installColors(ansiColors(dark: dark))
        view.nativeBackgroundColor = NSColor(hex: dark ? Theme.bg : "#FFFFFF")
        view.nativeForegroundColor = NSColor(hex: dark ? Theme.text : "#242B36")
        view.caretColor = NSColor(hex: dark ? Theme.accent : "#145EBA")
        view.selectedTextBackgroundColor = NSColor(hex: dark ? Theme.selection : "#CFE3FF")
        // Some CLIs emit literal RGB values chosen for the previous background.
        view.minimumContrastRatio = 4.5
        view.updateColorScheme(dark ? .dark : .light)
    }
}
