import SwiftUI
import AgentMasterCore

public struct ChangesPanel: View {
    let changes: [FileChange]
    /// Where relative paths are taken from: the session's working directory.
    let directory: String?
    let onPreview: (URL) -> Void
    @State private var expanded: Set<String> = []

    public init(changes: [FileChange], directory: String? = nil, onPreview: @escaping (URL) -> Void) {
        self.onPreview = onPreview
        self.changes = changes
        self.directory = directory
    }

    public var body: some View {
        if changes.isEmpty {
            EmptyHint("No changes yet")
        } else {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(changes) { change in
                    let url = FileActions.url(for: change.path, relativeTo: directory)
                    let showingDiff = expanded.contains(change.id)
                    HStack(spacing: 2) {
                        Button {
                            if let url { onPreview(url) } else { toggleDiff(change) }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: url == nil ? "doc.badge.clock" : "doc.text")
                                    .foregroundStyle(Palette.muted)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text((change.path as NSString).lastPathComponent).fontWeight(.medium)
                                    let path = url.map { FileActions.displayPath($0, relativeTo: directory) } ?? change.path
                                    let parent = (path as NSString).deletingLastPathComponent
                                    if !parent.isEmpty {
                                        Text(parent).font(.system(size: 11)).foregroundStyle(Palette.muted)
                                    }
                                }
                                .lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .help(url == nil ? "Show changes" : "Preview \(change.path)")
                        Button { toggleDiff(change) } label: {
                            HStack(spacing: 4) {
                                Text("+\(change.added)").foregroundStyle(Palette.success)
                                Text("−\(change.removed)").foregroundStyle(Palette.error)
                                Image(systemName: showingDiff ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 10)).foregroundStyle(Palette.muted)
                            }
                            .font(.system(size: 12).monospacedDigit()).fixedSize()
                        }
                        .help(showingDiff ? "Hide changes" : "Show changes")
                        .accessibilityLabel("Changes in \((change.path as NSString).lastPathComponent)")
                        .accessibilityValue(showingDiff ? "Expanded" : "Collapsed")
                    }
                    .buttonStyle(IconButtonStyle(size: 32))
                    .contextMenu { if let url { FileMenuItems(url: url) } }
                    if showingDiff { DiffView(change: change) }
                }
            }
        }
    }

    private func toggleDiff(_ change: FileChange) {
        if !expanded.insert(change.id).inserted { expanded.remove(change.id) }
    }
}

/// Inline unified diff. Syntax highlighting is M5.
public struct DiffView: View {
    let change: FileChange

    public init(change: FileChange) {
        self.change = change
    }

    public var body: some View {
        ScrollView(.horizontal) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(change.hunks.enumerated()), id: \.offset) { _, hunk in
                    // Codex patches carry no line numbers.
                    Text(hunk.oldStart == 0 && hunk.newStart == 0 ? "@@"
                         : "@@ -\(hunk.oldStart),\(hunk.oldLines) +\(hunk.newStart),\(hunk.newLines) @@")
                        .foregroundStyle(Palette.faint)
                        .padding(.vertical, 2)
                    ForEach(Array(hunk.lines.enumerated()), id: \.offset) { _, line in
                        DiffLineRow(line: line)
                    }
                }
            }
            .font(MuseFont.small)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).stroke(Palette.rule, lineWidth: 1))
    }
}

struct DiffLineRow: View {
    let line: DiffLine

    var body: some View {
        let (marker, foreground, background): (String, Color, Color) = {
            switch line.kind {
            case .added: return ("+", Palette.diffAddFg, Palette.diffAddBg)
            case .removed: return ("-", Palette.diffDelFg, Palette.diffDelBg)
            case .context: return (" ", Palette.muted, .clear)
            }
        }()
        Text(marker + line.text)
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background)
    }
}
