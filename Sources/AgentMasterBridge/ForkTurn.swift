import Foundation

/// A turn of a conversation that a fork can end with.
public struct ForkTurn: Identifiable, Equatable, Sendable {
    public let id: String
    public let prompt: String
    public let reply: String

    public init(id: String, prompt: String, reply: String) {
        self.id = id
        self.prompt = prompt
        self.reply = reply
    }

    /// From one `thread/turns/list` entry; nil while the turn runs, since Codex cannot fork through it.
    init?(_ json: [String: Any]) {
        guard let id = json["id"] as? String, json["status"] as? String != "inProgress" else { return nil }
        let items = json["items"] as? [[String: Any]] ?? []
        let content = items.first { $0["type"] as? String == "userMessage" }?["content"] as? [[String: Any]] ?? []
        self.init(id: id, prompt: content.compactMap { $0["text"] as? String }.joined(separator: "\n"),
                  reply: items.last { $0["type"] as? String == "agentMessage" }?["text"] as? String ?? "")
    }

    /// The turn at the middle of a scrolled-up terminal; nil when the rows fit no turn or several.
    public static func onScreen(_ screen: ForkScreen, turns: [ForkTurn]) -> ForkTurn? {
        let rows = screen.rows
        let prompts = rows.indices.filter { rows[$0].hasPrefix("› ") || rows[$0].hasPrefix("❯ ") }
        guard let row = prompts.last(where: { $0 <= screen.middle }) else { return nil }
        let matches = matching(rows[row], turns)
        if matches.count < 2 { return matches.first.map { turns[$0] } }
        // The same prompt was sent more than once ("continue"): compare what is on screen around it.
        let next = prompts.first { $0 > row }
        let following = next.map { Set(matching(rows[$0], turns)) }
        let shown = rows[(row + 1)..<(next ?? rows.count)].map(plain).filter { $0.count > 3 }
        let scores = matches.map { index in
            let reply = plain(turns[index].reply)
            return shown.filter(reply.contains).count + (following?.contains(index + 1) == true ? 1 : 0)
        }
        guard let best = scores.max(), best > 0, scores.filter({ $0 == best }).count == 1 else { return nil }
        return turns[matches[scores.firstIndex(of: best)!]]
    }

    /// A row holds the start of the prompt: the rest is wrapped or cut off.
    private static func matching(_ row: String, _ turns: [ForkTurn]) -> [Int] {
        let text = plain(String(row.dropFirst()))
        guard !text.isEmpty else { return [] }
        return turns.indices.filter { plain(turns[$0].prompt).hasPrefix(text) }
    }

    /// Without spaces and the Markdown marks and bullets that Codex draws differently from the source.
    private static func plain(_ text: String) -> String {
        text.filter { !$0.isWhitespace && !"*`#•⏺…".contains($0) }
    }
}

/// What a scrolled-up terminal shows: its rows, with any history above them, and the row at the middle of the view.
public struct ForkScreen: Equatable, Sendable {
    public let rows: [String]
    public let middle: Int

    public init(rows: [String], middle: Int) {
        self.rows = rows
        self.middle = middle
    }

    /// Codex scrolls its own full-screen view, so only the rows on screen are known. While scrolled up it shows
    /// "Back to bottom" above the input box, and keeps the prompt of the turn at the top in the first row.
    public init?(codex rows: [String]) {
        guard let end = rows.lastIndex(where: { $0.contains("↓ Back to bottom") }) else { return nil }
        self.init(rows: Array(rows[..<end]), middle: end / 2)
    }
}
