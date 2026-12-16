import SwiftUI
import QuickLookUI
import UniformTypeIdentifiers

public struct FilePreview: Identifiable {
    public let id = UUID()
    public let url: URL
    let line: Int?

    public var opensInBrowser: Bool {
        line == nil && ["html", "htm"].contains(url.pathExtension.lowercased())
    }

    var rendersMarkdown: Bool { line == nil && Self.isMarkdown(url) }

    static func isMarkdown(_ url: URL) -> Bool {
        ["md", "markdown", "mdown", "mkd"].contains(url.pathExtension.lowercased())
    }

    public init(url: URL, line: Int? = nil) {
        self.url = url
        self.line = line
    }
}

enum PreviewContent {
    case text(PreviewSource)
    case document
    case unavailable(String)

    static func read(_ url: URL) throws -> Self {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey])
        guard info.isRegularFile == true else { return .unavailable("Select a regular file to preview.") }
        if let type = info.contentType, type.conforms(to: .image) || type.conforms(to: .pdf) ||
            type.conforms(to: .rtf) || ["docx", "xlsx", "pptx", "pages", "numbers", "key"].contains(url.pathExtension.lowercased()) {
            return .document
        }
        let limit = 2 * 1024 * 1024
        guard (info.fileSize ?? 0) <= limit else { return .unavailable("Text preview is limited to 2 MB.") }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit, !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            return .unavailable("This file isn’t UTF-8 text.")
        }
        return .text(PreviewSource(text: text, markdown: FilePreview.isMarkdown(url)))
    }
}

// TextKit uses UTF-16 offsets. Index once off the main thread, then draw only the visible line numbers.
struct PreviewSource {
    let text: String
    let markdownHTML: String?
    let starts: [Int]

    init(text: String, markdown: Bool) {
        self.text = text
        markdownHTML = markdown ? MarkdownPreview.render(text) : nil
        var offsets = [0]
        for (index, unit) in text.utf16.enumerated() where unit == 10 { offsets.append(index + 1) }
        starts = offsets
    }

    func line(at offset: Int) -> Int {
        var low = 0, high = starts.count
        while high - low > 1 {
            let mid = (low + high) / 2
            if starts[mid] <= offset { low = mid } else { high = mid }
        }
        return low
    }
}

public struct FilePreviewPanel: View {
    let preview: FilePreview
    let directory: String
    let onInspect: (() -> Void)?
    let onClose: () -> Void
    @State private var content: PreviewContent?
    @State private var revision = 0
    @State private var rendered: Bool

    public init(preview: FilePreview, directory: String, onInspect: (() -> Void)? = nil, onClose: @escaping () -> Void) {
        self.preview = preview
        _rendered = State(initialValue: preview.rendersMarkdown)
        self.directory = directory
        self.onInspect = onInspect
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text").foregroundStyle(Palette.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(preview.url.lastPathComponent).font(.system(size: 13, weight: .semibold))
                    let path = FileActions.displayPath(preview.url, relativeTo: directory)
                    if path != preview.url.lastPathComponent {
                        Text(path).font(.system(size: 11)).foregroundStyle(Palette.muted)
                    }
                }
                .lineLimit(1).truncationMode(.middle).help(preview.url.path)
                Spacer(minLength: 0)
                if case .text(let source) = content, source.markdownHTML != nil {
                    Button { rendered.toggle() } label: {
                        Image(systemName: rendered ? "chevron.left.forwardslash.chevron.right" : "eye")
                    }
                    .help(rendered ? "Show source" : "Render Markdown")
                    .accessibilityLabel(rendered ? "Show source" : "Render Markdown")
                }
                Button { revision += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .help("Reload file").accessibilityLabel("Reload file")
                Menu { FileMenuItems(url: preview.url) } label: {
                    Image(systemName: "ellipsis").frame(width: 26, height: 28).contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("File actions").help("Open, copy path or show in Finder")
                if let onInspect {
                    Button(action: onInspect) { Image(systemName: "text.alignleft") }
                        .help("Show inspector").accessibilityLabel("Show inspector")
                }
                Button(action: onClose) { Image(systemName: "xmark") }
                    .help("Close preview").accessibilityLabel("Close preview")
            }
            .buttonStyle(IconButtonStyle())
            .padding(.horizontal, 12).frame(height: 52)
            .background(Palette.panel)
            Divider()
            Group {
                switch content {
                case nil:
                    ProgressView().controlSize(.small)
                case .text(let source):
                    if source.text.isEmpty {
                        EmptyHint("This file is empty")
                    } else if rendered, let html = source.markdownHTML {
                        MarkdownPreview(html: html, url: preview.url)
                    } else {
                        SourceView(source: source, line: preview.line)
                    }
                case .document:
                    DocumentView(url: preview.url)
                case .unavailable(let reason):
                    VStack(spacing: 12) {
                        Image(systemName: "doc.badge.ellipsis").font(.title)
                        Text(reason).multilineTextAlignment(.center).foregroundStyle(Palette.muted)
                        Button("Open Externally") { FileActions.open(preview.url) }.buttonStyle(OutlineButtonStyle())
                    }.padding(20)
                }
            }
            .id(revision)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(Palette.text)
        .background(Palette.bg)
        .task(id: revision) {
            content = nil
            let url = preview.url
            let result = await Task.detached(priority: .userInitiated) {
                do { return try PreviewContent.read(url) }
                catch { return PreviewContent.unavailable(error.localizedDescription) }
            }.value
            guard !Task.isCancelled else { return }
            content = result
        }
    }
}

private struct DocumentView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.autostarts = false
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {}

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) {
        view.close()
    }
}

private struct SourceView: NSViewRepresentable {
    let source: PreviewSource
    let line: Int?

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let text = NumberedText(frame: scroll.contentView.bounds)
        // The gutter uses TextKit 1. Select it before the first draw, not inside drawBackground.
        _ = text.layoutManager
        text.isEditable = false
        text.isRichText = false
        text.drawsBackground = false
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 12, height: 14)
        text.textContainer?.lineFragmentPadding = 0
        text.source = source
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = 40
        paragraph.headIndent = 40
        paragraph.lineSpacing = 3
        text.textStorage?.setAttributedString(NSAttributedString(string: source.text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular),
            .foregroundColor: NSColor(Palette.text),
            .paragraphStyle: paragraph
        ]))
        scroll.documentView = text
        if let line, line > 0, line <= source.starts.count {
            text.target = line - 1
            let range = NSRange(location: source.starts[line - 1], length: 0)
            DispatchQueue.main.async {
                text.setSelectedRange(range)
                text.scrollRangeToVisible(range)
                text.centerSelectionInVisibleArea(nil)
                text.needsDisplay = true
            }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}

private final class NumberedText: NSTextView {
    var source: PreviewSource?
    var target: Int?

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let source, let layout = layoutManager, let container = textContainer else { return }
        let origin = textContainerOrigin
        let visible = layout.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        layout.enumerateLineFragments(forGlyphRange: visible) { fragment, _, _, glyphs, _ in
            let offset = layout.characterIndexForGlyph(at: glyphs.location)
            let index = source.line(at: offset)
            let y = origin.y + fragment.minY
            if index == self.target {
                NSColor(Palette.selection).setFill()
                NSRect(x: 0, y: y, width: self.bounds.width, height: fragment.height).fill()
            }
            guard offset == source.starts[index] else { return }
            let number = String(index + 1) as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor(index == self.target ? Palette.accent : Palette.muted)
            ]
            number.draw(at: NSPoint(x: 42 - number.size(withAttributes: attrs).width, y: y + 1), withAttributes: attrs)
        }
    }
}
