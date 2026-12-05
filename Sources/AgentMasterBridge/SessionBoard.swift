import Foundation
import AgentMasterCore

/// The board's card for one session (ADR 0018): after each turn, `claude -p` on Haiku reads the task and the end
/// of the transcript and names the one thing the session is about, where it stands, what comes next and what,
/// if anything, the user has to answer or do. One session is one thing for the user, however many questions it asks.
public enum SessionBoard {
    /// The end of the conversation that is sent, in characters.
    static let conversationLimit = 12_000
    static let askLimit = 5

    public static let instructions = """
        You keep a work board for a developer who runs many coding-agent sessions; each session is one card. Below are \
        the session's task (the user's first prompt) and the end of its conversation. Reply with JSON only, in this shape:
        {"title": "...", "status": "needs_you" | "doing" | "done", "progress": "...", "next": "...", "asks": ["..."]}
        title: what the session is about, in a few words. status: needs_you when the agent waits for the user's \
        decision, answer or action; doing when the work goes on; done when it is finished. progress: one short sentence \
        on where it stands. next: one short sentence on what happens next, or null. asks: when status is needs_you, \
        each thing the user has to answer, decide or do, one short line each; otherwise []. \
        Write in the language the user wrote in.
        """

    static func input(prompt: String, entries: [TranscriptEntry]) -> String {
        "TASK: " + prompt.prefix(SessionTitler.replyLimit) + "\n\nRECENT CONVERSATION:\n"
            + SessionSummary.conversation(entries).suffix(conversationLimit)
    }

    /// The card in the answer, which may come wrapped in prose or a code fence; nil without valid JSON, a title
    /// or a known status. Blank asks are dropped.
    static func item(from answer: String) -> BoardItem? {
        guard let start = answer.firstIndex(of: "{"), let end = answer.lastIndex(of: "}"), start < end,
              let object = try? JSONSerialization.jsonObject(with: Data(answer[start...end].utf8)) as? [String: Any]
        else { return nil }
        func text(_ value: Any?) -> String? {
            (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        }
        guard let title = text(object["title"]), let status = (object["status"] as? String).flatMap(BoardStatus.init)
        else { return nil }
        let asks = ((object["asks"] as? [Any]) ?? []).compactMap(text)
        return BoardItem(title: title, status: status, progress: text(object["progress"]), next: text(object["next"]),
                         asks: Array(asks.prefix(askLimit)))
    }

    public static func run(prompt: String, entries: [TranscriptEntry], environment: [String: String], directory: URL,
                           timeout: TimeInterval = 90) async throws -> BoardItem {
        let output = try await SessionSummary.claude(input: input(prompt: prompt, entries: entries), instructions: instructions,
                                                     model: SessionTitler.model, environment: environment,
                                                     directory: directory, timeout: timeout)
        guard let item = item(from: output) else { throw SessionSummary.Failure.failed("claude returned no board card.") }
        return item
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
