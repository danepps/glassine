import Foundation
import PDFKit
import Testing
@testable import GlassineCore

/// Stands in for the window controller: records what the controller asked for
/// and does nothing to any view.
@MainActor
final class FakeFindDelegate: FindControllerDelegate {
    var clears = 0
    var updates: [(count: Int, current: Int, inProgress: Bool)] = []
    var shown: [Int] = []
    var stepStates: [Bool] = []
    var counts: [String] = []

    var accepts: (PDFSelection) -> Bool = { _ in true }

    func findControllerDidClear(_ controller: FindController) { clears += 1 }

    func findController(_ controller: FindController, accepts selection: PDFSelection) -> Bool {
        accepts(selection)
    }

    func findController(_ controller: FindController,
                        didUpdate matches: [PDFSelection],
                        current: Int,
                        inProgress: Bool) {
        updates.append((matches.count, current, inProgress))
    }

    func findController(_ controller: FindController,
                        show selection: PDFSelection,
                        at index: Int) {
        shown.append(index)
    }

    func findController(_ controller: FindController, canStep: Bool) {
        stepStates.append(canStep)
    }

    func findControllerCountDidChange(_ controller: FindController) {
        counts.append(controller.countText)
    }
}

/// A clock the test moves by hand, in place of the main queue's timers. A
/// timer runs when `advance` reaches its deadline and at no other moment, so
/// 'just before' and 'just after' mean the same on a busy machine as on an
/// idle one. Whole milliseconds, so that deadlines compare exactly.
@MainActor
final class ManualClock {
    private var now = 0
    private var timers: [(due: Int, work: @MainActor () -> Void)] = []

    func schedule(_ delay: TimeInterval, _ work: @escaping @MainActor @Sendable () -> Void) {
        timers.append((now + Int((delay * 1000).rounded()), work))
    }

    /// Moves the clock on, running what falls due in order of deadline, timers
    /// armed along the way included.
    func advance(milliseconds: Int) {
        let end = now + milliseconds
        while let next = timers.indices.filter({ timers[$0].due <= end })
            .min(by: { (timers[$0].due, $0) < (timers[$1].due, $1) }) {
            let timer = timers.remove(at: next)
            now = timer.due
            timer.work()
        }
        now = end
    }
}

/// The run loop's turns, taken by hand: one page of a search each.
@MainActor
final class ManualTurns {
    private var waiting: [@MainActor () -> Void] = []
    /// The controller holds its document weakly; whoever shows it owns it.
    let document: PDFDocument

    init(showing document: PDFDocument) { self.document = document }

    func next(_ work: @escaping @MainActor @Sendable () -> Void) { waiting.append(work) }

    /// Runs what was waiting when the turn began. False when nothing was.
    @discardableResult
    func take(_ count: Int = 1) -> Bool {
        var ran = false
        for _ in 0..<count {
            let due = waiting
            waiting.removeAll()
            for work in due { work(); ran = true }
        }
        return ran
    }

    func takeAll() { while take() {} }
}

@MainActor
@Suite("FindController")
struct FindControllerTests {

    /// Six pages, four "alpha"s each: 24 hits, and "omega" appears once.
    private func makeDocument() -> PDFDocument {
        makeTextPDF(pages: (0..<6).map { page in
            "alpha beta alpha gamma alpha delta alpha page \(page)"
                + (page == 3 ? " omega" : "")
        })
    }

    private func makeHarness(_ document: PDFDocument)
        -> (FindController, FakeFindDelegate, ManualClock, ManualTurns) {
        let clock = ManualClock(), turns = ManualTurns(showing: document)
        let controller = FindController(document: document, schedule: clock.schedule, nextTurn: turns.next)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate
        return (controller, delegate, clock, turns)
    }

    private func settle(_ controller: FindController, timeout: TimeInterval = 60) async {
        let deadline = Date().addingTimeInterval(timeout)
        while controller.findInProgress && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        // One more turn, so the batched highlight refresh has run.
        try? await Task.sleep(nanoseconds: 200_000_000)
    }

    @Test("A query reports its matches and then ends")
    func findReportsMatchesThenEnd() async {
        let document = makeDocument()
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate

        controller.startFind("alpha")
        #expect(controller.lastQuery == "alpha")
        #expect(controller.findInProgress)
        #expect(controller.countText == "")     // blank until the first hit
        await settle(controller)

        #expect(controller.matches.count == 24)
        #expect(controller.findInProgress == false)
        #expect(controller.matchIndex == 0)
        #expect(controller.countText == "1 of 24")
        #expect(delegate.shown.first == 0)      // the first hit is shown at once
        #expect(delegate.stepStates.contains(true))
        // The running total was on show while the search ran.
        #expect(delegate.counts.contains { $0.hasSuffix(" found…") })
    }

    @Test("A query matches accented and unaccented spellings alike")
    func findIgnoresDiacritics() async {
        let document = makeTextPDF(pages: [
            "Café cafe CAFÉ résumé resume naïve",
        ])
        let controller = FindController(document: document)
        controller.delegate = FakeFindDelegate()

        controller.startFind("cafe")
        await settle(controller)
        #expect(controller.matches.count == 3)

        controller.startFind("résumé")
        await settle(controller)
        #expect(controller.matches.count == 2)

        controller.startFind("naive")
        await settle(controller)
        #expect(controller.matches.count == 1)
    }

    @Test("The field's action with an unchanged query does not restart the search")
    func unchangedQueryIsANoOp() async {
        let document = makeDocument()
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate

        #expect(controller.search("alpha"))
        await settle(controller)
        controller.showMatch(5)
        #expect(delegate.shown == [0, 5])

        // The reader clicks into the document: the field sends "alpha" again.
        #expect(controller.search("alpha") == false)
        #expect(controller.search("  alpha ") == false)
        #expect(controller.matchIndex == 5)
        #expect(delegate.shown == [0, 5])           // no jump back to the first match
        #expect(controller.matches.count == 24)     // and the matches are untouched

        // A different query still starts a search; so does clearing.
        #expect(controller.search("omega"))
        #expect(controller.lastQuery == "omega")
        await settle(controller)
        #expect(controller.search(""))
        #expect(controller.lastQuery == "")
        #expect(controller.search("") == false)
    }

    @Test("A query with no matches says so; an empty query says nothing")
    func noMatches() async {
        let document = makeDocument()
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate

        controller.startFind("zzzznothing")
        await settle(controller)
        #expect(controller.matches.isEmpty)
        #expect(controller.countText == "No matches")
        #expect(delegate.stepStates.last == false)

        controller.startFind("")
        #expect(controller.lastQuery == "")
        #expect(controller.findInProgress == false)
        #expect(controller.countText == "")
    }

    @Test("Stepping wraps in both directions")
    func steppingWraps() async {
        let document = makeDocument()
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate

        controller.startFind("alpha")
        await settle(controller)
        let count = controller.matches.count
        #expect(count == 24)

        #expect(controller.step(by: -1, query: "alpha"))
        #expect(controller.matchIndex == count - 1)
        #expect(controller.countText == "\(count) of \(count)")

        #expect(controller.step(by: 1, query: "alpha"))
        #expect(controller.matchIndex == 0)
        #expect(controller.countText == "1 of \(count)")

        #expect(controller.step(by: 3, query: "alpha"))
        #expect(controller.matchIndex == 3)
    }

    @Test("A dense page yields after the first hits and cancels outstanding selections")
    func densePageCancellation() throws {
        let document = makeTextPDF(pages: [String(repeating: "word ", count: 300) + "finish"])
        let (controller, _, _, turns) = makeHarness(document)
        let count = document.findString("word", withOptions: []).count
        try #require(count > 64)
        controller.startFind("word")
        turns.take()
        #expect(controller.matches.count > 0 && controller.matches.count < count)
        controller.startFind("finish")
        turns.takeAll()
        #expect(controller.matches.map(\.string) == ["finish"])
        controller.startFind("word")
        turns.takeAll()
        #expect(controller.matches.count == count)
    }

    @Test("Return after typing a different query cannot step through the old results")
    func reviewStepAfterEditing() {
        let document = makeDocument()
        let (controller, delegate, _, turns) = makeHarness(document)
        controller.search("alpha")
        turns.takeAll()
        #expect(controller.matches.count == 24)
        #expect(controller.step(by: 1, query: "omega"))
        turns.takeAll()
        #expect(controller.lastQuery == "omega")
        #expect(controller.matches.map(\.string) == ["omega"])
        #expect(delegate.shown == [0, 0])
    }

    @Test("Stepping a query that already found nothing reports failure")
    func steppingWithNothingToStepTo() async {
        let document = makeDocument()
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate

        controller.startFind("zzzznothing")
        await settle(controller)
        // Same query, already searched, no hits: nowhere to go -- the app beeps.
        #expect(controller.step(by: 1, query: "zzzznothing") == false)
        // A different query restarts the search instead.
        #expect(controller.step(by: 1, query: "omega"))
        await settle(controller)
        #expect(controller.matches.count == 1)
    }

    @Test("A document swap clears the matches but keeps the query")
    func resetKeepsTheQuery() async {
        let document = makeDocument()
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate

        controller.startFind("alpha")
        await settle(controller)
        #expect(!controller.matches.isEmpty)

        let replacement = makeDocument()
        controller.reset(for: replacement)
        #expect(controller.matches.isEmpty)
        #expect(controller.findInProgress == false)
        #expect(controller.countText == "")
        #expect(controller.lastQuery == "alpha")    // the re-run needs it
        #expect(controller.document === replacement)
        #expect(delegate.stepStates.last == false)
    }

    @Test("A re-run after a swap lights the matches up without scrolling")
    func suppressedFirstScroll() async {
        let document = makeDocument()
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate

        controller.startFind("alpha", suppressFirstScroll: true)
        await settle(controller)
        #expect(controller.matches.count == 24)
        #expect(delegate.shown.isEmpty)             // never scrolled to a match
        #expect(controller.countText == "1 of 24")
    }

    @Test("The running total is batched, and the final count is exact")
    func runningTotalIsBatched() {
        let (controller, delegate, clock, turns) = makeHarness(makeDocument())
        controller.startFind("alpha")
        #expect(delegate.counts == [""])
        // The first hit is reported at once and the rest wait for the batch.
        turns.take(2)
        #expect(controller.matches.count == 8)
        #expect(delegate.counts == ["", "1 found…"])
        #expect(delegate.updates.count == 1)

        clock.advance(milliseconds: 149)
        #expect(delegate.counts.count == 2)
        clock.advance(milliseconds: 1)
        #expect(controller.countText == "8 found…")
        #expect(delegate.updates.count == 2)

        // The end sets the exact total even though no batch has run since.
        turns.takeAll()
        #expect(controller.countText == "1 of 24")
        // Stepping after the search has finished still reads exactly.
        controller.showMatch(4)
        #expect(controller.countText == "5 of 24")
        // The batch armed by a later hit lands after the end and changes nothing.
        let settled = delegate.counts.count
        clock.advance(milliseconds: 300)
        #expect(delegate.counts.count == settled)
        #expect(controller.countText == "5 of 24")
    }

    // MARK: One page a turn, and searches replaced while they run

    @Test("A search takes one page each turn and finds the pages in order")
    func onePagePerTurn() {
        let document = makeDocument()
        let (controller, delegate, _, turns) = makeHarness(document)
        controller.startFind("alpha")
        // Nothing is searched inside the call.
        #expect(controller.matches.isEmpty)
        for page in 1...6 {
            turns.take()
            #expect(controller.matches.count == page * 4)
            #expect(controller.findInProgress)
        }
        turns.take()
        #expect(!controller.findInProgress)
        #expect(!turns.take())
        #expect(controller.matches.map { document.index(for: $0.pages[0]) }
            == (0..<6).flatMap { [Int](repeating: $0, count: 4) })
        #expect(delegate.shown == [0])
    }

    @Test("A query replaced while it runs delivers nothing more")
    func replacedSearchIsSilent() {
        let document = makeDocument()
        let (controller, delegate, clock, turns) = makeHarness(document)
        controller.search("alpha")
        turns.take(2)
        #expect(controller.matches.count == 8)

        controller.search("omega")
        #expect(controller.matches.isEmpty)
        #expect(controller.countText == "")
        // The batch "alpha" armed lands before "omega" has a hit.
        clock.advance(milliseconds: 150)
        #expect(controller.countText == "")
        turns.takeAll()
        #expect(controller.matches.map(\.string) == ["omega"])
        #expect(controller.countText == "1 of 1")
        #expect(delegate.shown == [0, 0])
        #expect(!delegate.counts.contains("No matches"))
    }

    @Test("On the real run loop, a query replaced while it runs still finishes")
    func realReplacementFinishes() async {
        let document = makeTextPDF(pages: (0..<120).map { page in
            "alpha beta alpha gamma page \(page) omega"
        })
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate
        controller.startFind("alph")
        while controller.matches.isEmpty, controller.findInProgress {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        controller.startFind("omega")
        await settle(controller)
        #expect(controller.matches.count == 120)
        #expect(controller.matches.allSatisfy { $0.string == "omega" })
        #expect(controller.countText == "1 of 120")
    }

    @Test("Of several quick edits only the last is searched for")
    func quickEdits() {
        let (controller, delegate, _, turns) = makeHarness(makeDocument())
        for query in ["alpha", "o", "om", "omega"] { controller.search(query) }
        #expect(controller.lastQuery == "omega")
        turns.takeAll()
        #expect(controller.matches.count == 1)
        #expect(delegate.shown == [0])
        #expect(delegate.updates.last?.inProgress == false)
    }

    @Test("Clearing the field while a search runs ends it")
    func clearingEndsTheSearch() {
        let (controller, delegate, clock, turns) = makeHarness(makeDocument())
        controller.startFind("alpha")
        turns.take()
        controller.startFind("")
        let updates = delegate.updates.count
        #expect(!controller.findInProgress)
        turns.takeAll()
        clock.advance(milliseconds: 300)
        #expect(controller.matches.isEmpty)
        #expect(controller.countText == "")
        #expect(delegate.updates.count == updates)
    }

    @Test("Closing while a search runs drops it and tells the view nothing")
    func stopIsSilent() {
        let (controller, delegate, clock, turns) = makeHarness(makeDocument())
        controller.startFind("alpha")
        turns.take()
        let before = (delegate.clears, delegate.updates.count, delegate.counts, delegate.stepStates, delegate.shown)
        controller.stop()
        turns.takeAll()
        clock.advance(milliseconds: 300)
        #expect(controller.document == nil && controller.delegate == nil)
        #expect(controller.matches.isEmpty && !controller.findInProgress)
        #expect(controller.countText == "")
        #expect(before == (delegate.clears, delegate.updates.count, delegate.counts, delegate.stepStates, delegate.shown))
    }

    @Test("A document replaced while a search runs gets no matches from the old one")
    func replacedDocument() {
        let document = makeDocument()
        let replacement = makeTextPDF(pages: ["alpha", "beta"])
        let (controller, delegate, _, turns) = makeHarness(document)
        controller.startFind("alpha")
        turns.take(2)
        controller.reset(for: replacement)
        turns.takeAll()
        #expect(controller.matches.isEmpty)
        #expect(!controller.findInProgress)

        controller.startFind("alpha", suppressFirstScroll: true)
        turns.takeAll()
        #expect(controller.matches.count == 1)
        #expect(controller.matches.first?.pages.first?.document === replacement)
        #expect(delegate.shown == [0])      // only the first document's
    }

    @Test("The view's owner can refuse a match")
    func refusedMatches() {
        let (controller, delegate, _, turns) = makeHarness(makeDocument())
        delegate.accepts = { $0.pages[0].label != "1" }
        controller.startFind("alpha")
        turns.take()
        #expect(controller.matches.isEmpty && delegate.shown.isEmpty)
        turns.takeAll()
        #expect(controller.countText == "1 of 20")
    }

    @Test("Part of a ligature is found, and the whole ligature is marked")
    func partOfALigature() throws {
        // The first line holds U+FB03, U+FB00 and U+FB04; the second, letters.
        let text = "o\u{FB03}cial di\u{FB00}er wa\u{FB04}e\nofficial differ waffle"
        let document = makeTextPDF(pages: ["nothing here", text])
        let page = try #require(document.page(at: 1))
        try #require(page.string?.contains("o\u{FB03}cial") == true)
        let (controller, _, _, turns) = makeHarness(document)
        func first(_ query: String) -> String? {
            controller.startFind(query)
            turns.takeAll()
            #expect(controller.matches.count == 2, "\(query)")
            return controller.matches.first?.string
        }
        #expect(first("ficial") == "\u{FB03}cial")
        #expect(first("of") == "o\u{FB03}")
        #expect(first("DIF") == "di\u{FB00}")
        #expect(first("waff") == "wa\u{FB04}")
        #expect(first("official") == "o\u{FB03}cial")
        #expect(first("o\u{FB03}cial") == "o\u{FB03}cial")
    }

    @Test("Stepping while the search is still running leaves it alone")
    func steppingDuringASearchDoesNotRestartIt() async {
        let document = makeDocument()
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate

        controller.startFind("alpha")
        let clearsAfterStart = delegate.clears
        // ⌘G straight away: either a match is already in and it steps, or the
        // search is still running and it waits. Never a restart.
        #expect(controller.step(by: 1, query: "alpha"))
        #expect(delegate.clears == clearsAfterStart)
        await settle(controller)
        #expect(controller.matches.count == 24)
    }
}
