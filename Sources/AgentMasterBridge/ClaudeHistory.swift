import Foundation

/// A Claude Code transcript split into turns, to copy it up to one of them. Each record names its parent, so a
/// rewind leaves the abandoned turns in the file beside the ones that replaced them. A record belongs to the
/// nearest prompt above it, which keeps the results of parallel tool calls with their turn.
struct ClaudeHistory {
    /// The turns of the current conversation, oldest first.
    private(set) var turns: [ForkTurn] = []
    private var records: [Record] = []

    private struct Record {
        let line: Data
        let id: String?
        /// For a `last-prompt` line, the record it points to.
        let leaf: String?
        let isReply: Bool
        let isCompaction: Bool
        /// The index of the prompt this record belongs to; nil before the first prompt and for lines without an id.
        var prompt: Int?
    }

    init(_ data: Data) {
        var parents: [String?] = [], prompts: [Int: String] = [:], replies: [Int: String] = [:]
        var index: [String: Int] = [:], last: Int?
        for line in data.split(separator: 10) {
            guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            let row = records.count, id = json["uuid"] as? String
            records.append(Record(line: line, id: id, leaf: json["leafUuid"] as? String,
                                  isReply: json["type"] as? String == "assistant" && json["isSidechain"] as? Bool != true,
                                  isCompaction: json["subtype"] as? String == "compact_boundary", prompt: nil))
            parents.append(json["parentUuid"] as? String ?? Self.beforeCompaction(json) { index[$0] != nil })
            guard let id else { continue }
            index[id] = row
            guard json["isSidechain"] as? Bool != true, let type = json["type"] as? String,
                  type == "user" || type == "assistant" else { continue }
            last = row
            if type == "user" { prompts[row] = Self.prompt(json) } else { replies[row] = Self.text(json) }
        }
        // Parents nearly always come first in the file; follow the rest up.
        for row in records.indices where records[row].id != nil {
            var path: [Int] = [], at: Int? = row, owner: Int?
            var seen = Set<Int>()
            while let current = at, seen.insert(current).inserted {
                if prompts[current] != nil { owner = current; break }
                if let known = records[current].prompt { owner = known; break }
                path.append(current)
                at = parents[current].flatMap { index[$0] }
            }
            if prompts[row] != nil { records[row].prompt = row }
            for member in path { records[member].prompt = owner }
        }
        var answers: [Int: String] = [:]
        for row in replies.keys.sorted() {
            if let owner = records[row].prompt { answers[owner] = replies[row] }
        }
        var at = last.flatMap { records[$0].prompt }, chain: [Int] = []
        while let current = at, !chain.contains(current) {
            chain.append(current)
            at = parents[current].flatMap { index[$0] }.flatMap { records[$0].prompt }
        }
        turns = chain.reversed().map {
            ForkTurn(id: records[$0].id!, prompt: prompts[$0]!, reply: answers[$0] ?? "")
        }
    }

    /// The transcript as it was after turn `id`; nil when there is no such turn.
    func through(_ id: String) -> Data? {
        guard let end = turns.firstIndex(where: { $0.id == id }) else { return nil }
        let kept = Set(turns[...end].map(\.id))
        let next = end + 1 < turns.count ? records.firstIndex { $0.id == turns[end + 1].id } : nil
        // A compaction after the turn's last reply is left out: its summary can cover later turns
        // ("Summarize from here"), and without it the fork has the turns themselves.
        let own = records.indices.filter { row in records[row].prompt.map { records[$0].id == id } == true }
        let reply = own.last { records[$0].isReply } ?? -1
        let compaction = own.first { $0 > reply && records[$0].isCompaction }
        var ids = Set<String>(), output = Data()
        for (row, record) in records.enumerated() where record.id != nil {
            if let compaction, row >= compaction, record.prompt.map({ records[$0].id == id }) == true { continue }
            let known = record.prompt.map { kept.contains(records[$0].id!) } ?? (row < next ?? records.count)
            if known { ids.insert(record.id!) }
        }
        for (row, record) in records.enumerated() {
            let keep = record.id.map(ids.contains)
                ?? (row < next ?? records.count && record.leaf.map(ids.contains) != false)
            guard keep else { continue }
            output += record.line
            output.append(10)
        }
        return output
    }

    /// A compaction starts a new root. It follows the last message it kept: after "Summarize up to here" those are
    /// the turns below that point, while its logical parent is the last one summarized.
    private static func beforeCompaction(_ json: [String: Any], isKnown: (String) -> Bool) -> String? {
        let preserved = (json["compactMetadata"] as? [String: Any])?["preservedMessages"] as? [String: Any]
        return (preserved?["uuids"] as? [String])?.last(where: isKnown) ?? json["logicalParentUuid"] as? String
    }

    /// What the user sent; nil for tool results and the text Claude Code adds itself.
    private static func prompt(_ json: [String: Any]) -> String? {
        guard json["isMeta"] as? Bool != true, json["isCompactSummary"] as? Bool != true else { return nil }
        let content = (json["message"] as? [String: Any])?["content"]
        if let blocks = content as? [[String: Any]], blocks.contains(where: { $0["type"] as? String == "tool_result" }) { return nil }
        let text = Self.text(json) ?? ""
        if text.hasPrefix("<command-message>") {   // a skill: shown as it was typed
            func tag(_ name: String) -> String? {
                text.components(separatedBy: "<\(name)>").dropFirst().first?.components(separatedBy: "</\(name)>").first
            }
            return [tag("command-name"), tag("command-args")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        }
        guard !text.hasPrefix("[Request interrupted by user"),
              text.range(of: "^<[a-z-]+>", options: .regularExpression) == nil else { return nil }
        // An image on its own still starts a turn.
        return text.isEmpty && !(content is [[String: Any]]) ? nil : text
    }

    private static func text(_ json: [String: Any]) -> String? {
        let content = (json["message"] as? [String: Any])?["content"]
        if let text = content as? String { return text }
        let texts = (content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    }
}
