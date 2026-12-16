import SwiftUI
import AgentMasterCore

/// Compact usage details for the header tooltip and context warning.
public enum HeaderUsage {
    public struct Part: Equatable {
        public let text: String
        public let warning: Bool
    }

    public static let contextWarningPercent = 80

    public static func parts(usage: Usage?, mode: String?) -> [Part] {
        var parts: [Part] = []
        if let model = usage?.modelName { parts.append(Part(text: model, warning: false)) }
        if let mode { parts.append(Part(text: mode == "bypassPermissions" ? "bypass" : mode, warning: false)) }
        if let percent = usage?.contextUsedPercent {
            parts.append(Part(text: "ctx \(percent)%", warning: percent >= contextWarningPercent))
        }
        if let usage { parts.append(Part(text: String(format: "$%.2f", usage.costUSD), warning: false)) }
        return parts
    }

    public static func tokens(_ usage: Usage?) -> String? {
        usage.map { "↑\(TokenFormat.short($0.inputTokens)) ↓\(TokenFormat.short($0.outputTokens))" }
    }
}

public struct SessionUsage: View {
    let usage: Usage?
    let mode: String?
    @State private var showUsage = false

    public init(usage: Usage?, mode: String?) {
        self.usage = usage
        self.mode = mode
    }

    public var body: some View {
        let percent = usage?.contextUsedPercent
        let details = HeaderUsage.parts(usage: usage, mode: mode)
        let warning = details.contains(where: \.warning)
        return Button { showUsage.toggle() } label: {
            HStack(spacing: 5) {
                if let model = usage?.modelName { Text(model).lineLimit(1).frame(maxWidth: 150) }
                Image(systemName: "gauge.with.dots.needle.50percent")
                if let percent { Text("\(percent)%").monospacedDigit() }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(warning ? Palette.warning : Palette.muted)
        }
        .buttonStyle(IconButtonStyle())
        .help(details.map(\.text).joined(separator: " · "))
        .accessibilityLabel("Model, permissions and usage")
        .popover(isPresented: $showUsage) {
            VStack(alignment: .leading, spacing: 8) {
                if let model = usage?.modelName { LabeledContent("Model", value: model) }
                if let mode { LabeledContent("Permissions", value: mode) }
                if let percent { LabeledContent("Context", value: "\(percent)%") }
                if let tokens = HeaderUsage.tokens(usage) { LabeledContent("Tokens", value: tokens) }
                if let usage { LabeledContent("Cost", value: String(format: "$%.2f", usage.costUSD)) }
            }.frame(minWidth: 216).padding(16)
        }
    }
}
