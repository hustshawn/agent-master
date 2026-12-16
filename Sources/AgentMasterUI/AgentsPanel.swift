import SwiftUI
import AgentMasterCore

public struct AgentsPanel: View {
    let subagents: [SubagentInfo]
    let mainActive: Bool

    public init(subagents: [SubagentInfo], mainActive: Bool) {
        self.subagents = subagents
        self.mainActive = mainActive
    }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "terminal")
                    Text("Main agent").fontWeight(.medium)
                    Spacer()
                    if mainActive { Text("Running").foregroundStyle(Palette.teal) }
                }
                ForEach(subagents) { agent in
                    HStack(spacing: 6) {
                        Image(systemName: agent.finished ? "checkmark.circle.fill" : "circle.lefthalf.filled")
                            .foregroundStyle(agent.finished ? Palette.success : Palette.teal)
                            .accessibilityLabel(agent.finished ? "Finished" : "Running")
                        Text(agent.description ?? agent.type).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(DurationFormat.short(agent.elapsed(at: context.date)))
                            .monospacedDigit().foregroundStyle(Palette.muted)
                    }
                }
            }
            .padding(.horizontal, 6)
            .font(.system(size: 13))
        }
    }
}
