import XCTest
@testable import AgentMasterCore

final class SessionOverviewTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func entry(_ id: String, project: String = "/p/a", status: SessionStatus = .idle, minutesAgo: Double = 1,
                       unseen: Bool = false, exitCode: Int32? = nil, attention: String? = nil,
                       lastMessage: String? = nil, item: BoardItem? = nil, dismissed: Set<String> = [],
                       endReason: String? = nil) -> OverviewEntry {
        OverviewEntry(id: id, projectPath: project, title: "title-\(id)", agentName: "Claude Code", status: status,
                      attentionMessage: attention, lastMessage: lastMessage, exitCode: exitCode, endReason: endReason,
                      lastActivityAt: now.addingTimeInterval(-minutesAgo * 60), unseen: unseen, item: item,
                      dismissed: dismissed)
    }

    private func item(_ title: String, _ status: BoardStatus, asks: [String] = []) -> BoardItem {
        BoardItem(title: title, status: status, progress: "p-\(title)", next: "n-\(title)", asks: asks)
    }

    private func card(_ entry: OverviewEntry) -> String? {
        SessionOverview.card(for: entry, now: now).map { "\($0.status.rawValue):\($0.title)" }
    }

    func testAnIdleSessionIsOneCardWithWhatItAsks() {
        let asking = SessionOverview.card(for: entry("a", item: item("Clean up", .needsYou, asks: ["Q1?", "Q2?"])), now: now)
        XCTAssertEqual(asking?.status, .needsYou)
        XCTAssertEqual(asking?.title, "Clean up")
        XCTAssertEqual(asking?.asks, ["Q1?", "Q2?"])
        XCTAssertEqual(asking?.progress, "p-Clean up")
        XCTAssertEqual(asking?.next, "n-Clean up")
        XCTAssertEqual(asking?.sessionId, "a")
        XCTAssertEqual(asking?.sessionTitle, "title-a")
        XCTAssertEqual(card(entry("a", item: item("Build", .doing))), "doing:Build")
        XCTAssertEqual(card(entry("a", unseen: true, item: item("Ship", .done))), "done:Ship")
        XCTAssertNil(card(entry("a", unseen: false, item: item("Ship", .done))), "a done task goes once seen")
    }

    func testALiveRequestIsTheAskOfTheSessionsCard() {
        let live = SessionOverview.card(for: entry("a", status: .needsAttention, attention: "Allow rm -rf build?",
                                                   item: item("Clean up", .doing)), now: now)
        XCTAssertEqual(live?.status, .needsYou)
        XCTAssertEqual(live?.title, "Clean up")
        XCTAssertEqual(live?.asks, ["Allow rm -rf build?"])
        XCTAssertEqual(SessionOverview.card(for: entry("a", status: .needsAttention, attention: "Allow?"), now: now)?.title,
                       "title-a", "before any list, the session's own title")
    }

    func testARunningSessionIsWorkInProgress() {
        XCTAssertEqual(card(entry("a", status: .running, item: item("Clean up", .needsYou, asks: ["Q?"]))), "doing:Clean up",
                       "once a new turn runs, the last turn's asks are being answered")
        let working = SessionOverview.card(for: entry("a", status: .running), now: now)
        XCTAssertEqual(working?.title, "title-a")
        XCTAssertEqual(working?.progress, "Working")
        XCTAssertEqual(working?.asks, [])
    }

    func testWithoutATaskYetAFinishedSessionShowsItsReply() {
        let done = SessionOverview.card(for: entry("a", unseen: true, lastMessage: "\n Fixed it.\nDetails"), now: now)
        XCTAssertEqual(done?.status, .done)
        XCTAssertEqual(done?.title, "title-a")
        XCTAssertEqual(done?.progress, "Fixed it.")
        XCTAssertNil(card(entry("a")), "idle, seen, nothing known: nothing to show")
    }

    func testOnlyAFailedExitShowsUp() {
        XCTAssertEqual(card(entry("a", status: .ended, exitCode: 1, item: item("Build", .doing))), "needs_you:Build")
        XCTAssertEqual(SessionOverview.card(for: entry("a", status: .ended, exitCode: 1), now: now)?.asks, ["Exited with code 1"])
        XCTAssertNil(card(entry("a", status: .ended, exitCode: 0, item: item("Build", .doing))))
        XCTAssertNil(card(entry("a", status: .ended)))
        // Killed by a signal: no exit code, and no SessionEnd came first.
        let killed = SessionOverview.card(for: entry("a", status: .ended, endReason: "process_exit"), now: now)
        XCTAssertEqual(killed?.asks, ["Exited unexpectedly"])
        XCTAssertNil(card(entry("a", status: .ended, endReason: "prompt_input_exit")), "the agent ended on its own")
    }

    func testADismissedCardStaysAwayUntilItChanges() {
        let asking = entry("a", item: item("Decide", .needsYou, asks: ["Q?"]))
        let key = try! XCTUnwrap(SessionOverview.card(for: asking, now: now)).key
        XCTAssertNil(card(entry("a", item: item("Decide", .needsYou, asks: ["Q?"]), dismissed: [key])), "same state")
        XCTAssertNotNil(card(entry("a", item: item("Decide", .needsYou, asks: ["Another?"]), dismissed: [key])), "a new ask")
        XCTAssertEqual(card(entry("a", item: item("Decide", .doing), dismissed: [key])), "doing:Decide", "its state changed")
        let live = try! XCTUnwrap(SessionOverview.card(for: entry("a", status: .needsAttention, attention: "Allow rm?"), now: now))
        XCTAssertNil(card(entry("a", status: .needsAttention, attention: "Allow rm?", dismissed: [live.key])))
        XCTAssertNotNil(card(entry("a", status: .needsAttention, attention: "Allow mv?", dismissed: [live.key])))
        let working = try! XCTUnwrap(SessionOverview.card(for: entry("a", status: .running), now: now))
        XCTAssertNotNil(card(entry("a", status: .running, dismissed: [working.key])), "a working session always shows")
    }

    func testTheBoardHasOneCardPerSessionAndListsTheOthersApart() {
        let board = SessionOverview.board([
            entry("old", minutesAgo: 25 * 60, item: item("forgotten", .doing)),
            entry("x", project: "/p/x", minutesAgo: 30, item: item("x-ask", .needsYou)),
            entry("y", project: "/p/y", minutesAgo: 2, item: item("y-ask", .needsYou, asks: ["1?", "2?"])),
            entry("z", status: .running, minutesAgo: 5),
            entry("old-unseen", minutesAgo: 25 * 60, unseen: true, item: item("finished", .done)),
            entry("today", minutesAgo: 90),
            entry("today-acked", minutesAgo: 10, item: item("nothing", .needsYou), dismissed: ["needs_you:nothing:"]),
            entry("exited", status: .ended, exitCode: 0),
        ], now: now)
        XCTAssertEqual(board.needsYou.map(\.title), ["y-ask", "x-ask"])
        XCTAssertEqual(board.doing.map(\.sessionId), ["z"])
        XCTAssertEqual(board.done.map(\.title), ["finished"], "unseen outranks stale")
        XCTAssertEqual(board.quiet.map(\.id), ["today-acked", "today"], "touched today, nothing on the board")
        XCTAssertEqual(board.stale.map(\.id), ["old"])
        XCTAssertEqual(board.waiting, 2, "two sessions wait, however many questions they ask")
    }
}
