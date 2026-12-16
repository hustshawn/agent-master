import SwiftUI

public struct PanelSection<Content: View>: View {
    let title: String
    let content: Content
    @State private var expanded = true

    public init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.muted).frame(width: 14)
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(IconButtonStyle())
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded { content }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}
