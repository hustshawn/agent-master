import SwiftUI
import WebKit
import UniformTypeIdentifiers
import cmark_gfm
import cmark_gfm_extensions

struct MarkdownPreview: NSViewRepresentable {
    let html: String
    let url: URL

    // Called by the file reader off the main thread. Keep cmark's safe defaults for raw HTML and links.
    nonisolated static func render(_ markdown: String) -> String? {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else { return nil }
        defer { cmark_parser_free(parser) }
        for name in ["table", "strikethrough", "tasklist", "autolink"] {
            if let ext = cmark_find_syntax_extension(name) {
                cmark_parser_attach_syntax_extension(parser, ext)
            }
        }
        cmark_parser_feed(parser, markdown, markdown.utf8.count)
        guard let document = cmark_parser_finish(parser) else { return nil }
        defer { cmark_node_free(document) }
        guard let buffer = cmark_render_html(document, CMARK_OPT_DEFAULT, cmark_parser_get_syntax_extensions(parser))
        else { return nil }
        defer { free(buffer) }
        return String(cString: buffer)
    }

    // WebKit cannot read file: subresources from an in-memory page. Serve relative images
    // from the document's directory without giving the page general filesystem access.
    nonisolated static func image(at request: URL, in directory: URL) throws -> (data: Data, mime: String) {
        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        let file = root.appendingPathComponent(request.path).resolvingSymlinksInPath().standardizedFileURL
        guard request.host == "local", file.pathComponents.starts(with: root.pathComponents),
              let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image),
              let mime = type.preferredMIMEType,
              try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw URLError(.noPermissionsToReadFile) }
        return (try Data(contentsOf: file, options: .mappedIfSafe), mime)
    }

    func makeCoordinator() -> Coordinator { Coordinator(directory: url.deletingLastPathComponent()) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.setURLSchemeHandler(context.coordinator, forURLScheme: "preview")
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.underPageBackgroundColor = .white
        view.loadHTMLString("""
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src preview: data:">
        <style>
        :root { color-scheme: only light; background: #fff; color: #1f2328; font: 16px/1.5 -apple-system, BlinkMacSystemFont, sans-serif }
        body { max-width: 72ch; margin: auto; padding: clamp(16px, 5vw, 32px); overflow-wrap: anywhere }
        body > :first-child { margin-top: 0 }
        body > :last-child { margin-bottom: 0 }
        h1,h2,h3,h4,h5,h6 { margin: 24px 0 16px; font-weight: 600; line-height: 1.25 }
        h1,h2 { padding-bottom: .3em; border-bottom: 1px solid #d1d9e0; text-wrap: balance }
        h1 { font-size: clamp(1.65em, 5.8vw, 2em) } h2 { font-size: 1.5em } h3 { font-size: 1.25em }
        h4 { font-size: 1em } h5 { font-size: .875em } h6 { font-size: .85em; color: #59636e }
        p,ol,ul,pre,blockquote,table { margin: 0 0 16px }
        ol,ul { padding-left: 2em } li + li { margin-top: .25em }
        li > p { margin-top: 16px } li > :is(ol,ul),blockquote > :last-child { margin-bottom: 0 }
        li:has(> input[type=checkbox]) { list-style: none }
        input[type=checkbox] { margin: 0 .2em 0 -1.4em; vertical-align: middle }
        a { color: #0969da; text-decoration: underline; text-underline-offset: .2em }
        img { max-width: 100%; height: auto; vertical-align: middle }
        code,pre { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 85% }
        code { padding: .2em .4em; background: #818b981f; border-radius: 6px }
        pre { padding: 16px; overflow: auto; line-height: 1.45; background: #f6f8fa; border-radius: 6px }
        pre code { padding: 0; background: transparent; font-size: inherit }
        blockquote { margin-inline: 0; padding: 0 1em; border-left: .25em solid #d1d9e0; color: #59636e }
        table { display: block; max-width: 100%; overflow: auto; border-collapse: collapse; overflow-wrap: normal }
        th,td { padding: 6px 13px; border: 1px solid #d1d9e0 }
        th { font-weight: 600 } tbody tr:nth-child(even) { background: #f6f8fa }
        hr { margin: 24px 0; border: 0; height: .25em; background: #d1d9e0 }
        @media (max-width: 420px) { :root { font-size: 14px } }
        </style>
        <body>\(html)</body>
        """, baseURL: URL(string: "preview://local/"))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKURLSchemeHandler {
        let directory: URL
        var loads: [ObjectIdentifier: Task<Void, Never>] = [:]

        init(directory: URL) { self.directory = directory }

        func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
            guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
            let id = ObjectIdentifier(task)
            loads[id] = Task { [directory] in
                defer { loads[id] = nil }
                do {
                    let image = try await Task.detached { try MarkdownPreview.image(at: url, in: directory) }.value
                    guard !Task.isCancelled else { return }
                    task.didReceive(URLResponse(url: url, mimeType: image.mime,
                                                expectedContentLength: image.data.count, textEncodingName: nil))
                    task.didReceive(image.data)
                    task.didFinish()
                } catch {
                    if !Task.isCancelled { task.didFailWithError(error) }
                }
            }
        }

        func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
            loads.removeValue(forKey: ObjectIdentifier(task))?.cancel()
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard action.navigationType == .linkActivated else { return decisionHandler(.allow) }
            decisionHandler(.cancel)
            if let url = action.request.url, let scheme = url.scheme, ["https", "http"].contains(scheme.lowercased()) {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
