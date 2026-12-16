import XCTest
@testable import AgentMasterUI

final class FilePreviewTests: XCTestCase {
    func testDocumentsPreferRenderedViewsUnlessTargetingALine() {
        for ext in ["md", "MD", "markdown", "mdown"] {
            let url = URL(fileURLWithPath: "/project/Notes." + ext)
            XCTAssertTrue(FilePreview(url: url).rendersMarkdown)
            XCTAssertFalse(FilePreview(url: url, line: 17).rendersMarkdown)
        }
        for ext in ["html", "HTM", "HTML"] {
            let url = URL(fileURLWithPath: "/project/Report." + ext)
            XCTAssertTrue(FilePreview(url: url).opensInBrowser)
            XCTAssertFalse(FilePreview(url: url, line: 3).opensInBrowser)
        }
        let code = FilePreview(url: URL(fileURLWithPath: "/project/report.html.swift"))
        XCTAssertFalse(code.opensInBrowser)
        XCTAssertFalse(code.rendersMarkdown)
    }

    func testMarkdownPreviewRetainsSourceAndRendersLocalImagesAndTables() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: file) }
        let text = """
        # 界面检查

        ![Example](images/example.png)

        | File | Status |
        | ---- | ------ |
        | **Notes** | OK |

        <script>alert(1)</script>
        """
        try Data(text.utf8).write(to: file)
        guard case .text(let source) = try PreviewContent.read(file) else { return XCTFail("Expected text") }
        XCTAssertEqual(source.text, text)
        let html = try XCTUnwrap(source.markdownHTML)
        XCTAssertTrue(html.contains("<h1>界面检查</h1>"))
        XCTAssertTrue(html.contains("src=\"images/example.png\""))
        XCTAssertTrue(html.contains("<table>"))
        XCTAssertTrue(html.contains("<strong>Notes</strong>"))
        XCTAssertFalse(html.contains("<script>"))
    }

    func testTextPreservesUnicodeAndLocatesLinesAcrossCRLF() throws {
        let text = "你好 🧭\r\nsecond\r\n"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(text.utf8).write(to: file)
        guard case .text(let source) = try PreviewContent.read(file) else { return XCTFail("Expected text") }
        XCTAssertEqual(source.text, text)
        XCTAssertNil(source.markdownHTML)
        XCTAssertEqual(source.starts, [0, 7, 15])
        XCTAssertEqual(source.line(at: 8), 1)
        XCTAssertEqual(source.line(at: 15), 2)
    }

    func testMarkdownLoadsOnlyImagesWithinTheDocumentFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = folder.appendingPathComponent("a b.png")
        try Data([1, 2, 3]).write(to: image)
        let outside = root.appendingPathComponent("outside.png")
        try Data([4, 5]).write(to: outside)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.png"), withDestinationURL: outside)
        try Data("text".utf8).write(to: folder.appendingPathComponent("notes.txt"))
        let bytes = try MarkdownPreview.image(at: URL(string: "preview://local/a%20b.png")!, in: folder)
        XCTAssertEqual(bytes.data, Data([1, 2, 3]))
        XCTAssertEqual(bytes.mime, "image/png")
        for path in ["link.png", "notes.txt", "%2E%2E/outside.png"] {
            XCTAssertThrowsError(try MarkdownPreview.image(at: URL(string: "preview://local/" + path)!, in: folder))
        }
    }

    func testBinaryAndLargeFilesAreNotRenderedAsText() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        for bytes in [Data([65, 0, 66]), Data(repeating: 65, count: 2_100_000)] {
            try bytes.write(to: file)
            guard case .unavailable = try PreviewContent.read(file) else { return XCTFail("Expected fallback") }
        }
    }

    func testImagesAndDocumentsUseSystemPreview() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("%PDF-1.7".utf8).write(to: file)
        guard case .document = try PreviewContent.read(file) else { return XCTFail("Expected document") }
    }
}
