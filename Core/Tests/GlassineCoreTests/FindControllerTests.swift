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

    func findControllerDidClear(_ controller: FindController) { clears += 1 }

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

/// The `PDFDocumentDelegate` half of `GlassineDocument`, so a real PDFKit search
/// reaches the controller the way it does in the app. `sink` can be detached to
/// simulate PDFKit never reporting the end of a cancelled search.
final class FindForwarder: NSObject, PDFDocumentDelegate {
    @MainActor var sink: FindSink?

    func didMatchString(_ instance: PDFSelection) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { sink?.findDidMatch(instance) }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.sink?.findDidMatch(instance) }
            }
        }
    }

    func documentDidEndDocumentFind(_ notification: Notification) {
        let source = notification.object as? PDFDocument
        if Thread.isMainThread {
            MainActor.assumeIsolated { deliver(source) }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.deliver(source) }
            }
        }
    }

    @MainActor
    private func deliver(_ source: PDFDocument?) {
        guard let sink else { return }
        if let source { sink.findDidEnd(in: source) } else { sink.findDidEnd() }
    }
}

/// A `PDFDocument` whose asynchronous find is recorded instead of run, so the
/// cancellation state machine can be driven one callback at a time. Its pages
/// are real, so the selections handed to `findDidMatch` are real too.
final class ProbeDocument: PDFDocument {
    var started: [String] = []
    var cancelCount = 0
    var onCancel: (() -> Void)?
    var cancellationEndsFinding = true
    /// Searches begun from inside `cancelFindString`. Real PDFKit accepts such
    /// a search and never runs it, leaving `isFinding` true; they are kept out
    /// of `started` so a test that expects a query to have started fails.
    var droppedBegins: [String] = []
    private var finding = false
    private var insideCancel = false

    override var isFinding: Bool { finding }

    override func beginFindString(_ string: String, withOptions options: NSString.CompareOptions) {
        finding = true
        guard !insideCancel else {
            droppedBegins.append(string)
            return
        }
        started.append(string)
    }

    override func cancelFindString() {
        cancelCount += 1
        if cancellationEndsFinding { finding = false }
        insideCancel = true
        onCancel?()
        insideCancel = false
    }

    /// A selection that really belongs to this document, for the identity checks.
    func firstMatch(_ text: String) -> PDFSelection {
        guard let selection = findString(text, withOptions: [.caseInsensitive]).first else {
            fatalError("the probe document does not contain \(text)")
        }
        return selection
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

func makeProbeDocument() -> ProbeDocument {
    let data = makeTextPDFData(pages: (0..<3).map {
        "alpha beta gamma delta omega page \($0)"
    })
    guard let document = ProbeDocument(data: data) else {
        fatalError("could not read back the probe PDF")
    }
    return document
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
        let forwarder = FindForwarder()
        document.delegate = forwarder
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate
        forwarder.sink = controller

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
        let forwarder = FindForwarder()
        document.delegate = forwarder
        let controller = FindController(document: document)
        controller.delegate = FakeFindDelegate()
        forwarder.sink = controller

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
        let forwarder = FindForwarder()
        document.delegate = forwarder
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate
        forwarder.sink = controller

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
        let forwarder = FindForwarder()
        document.delegate = forwarder
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate
        forwarder.sink = controller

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
        let forwarder = FindForwarder()
        document.delegate = forwarder
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate
        forwarder.sink = controller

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

    @Test("Stepping a query that already found nothing reports failure")
    func steppingWithNothingToStepTo() async {
        let document = makeDocument()
        let forwarder = FindForwarder()
        document.delegate = forwarder
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate
        forwarder.sink = controller

        controller.startFind("zzzznothing")
        await settle(controller)
        // Same query, already searched, no hits: nowhere to go -- the app beeps.
        #expect(controller.step(by: 1, query: "zzzznothing") == false)
        // A different query restarts the search instead.
        #expect(controller.step(by: 1, query: "omega"))
        await settle(controller)
        #expect(controller.matches.count == 1)
    }

    @Test("Replacing a running query drops the old search's stragglers")
    func stragglersAreDropped() async {
        let document = makeDocument()
        let forwarder = FindForwarder()
        document.delegate = forwarder
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate
        // Detached: PDFKit's own callbacks for the first search go nowhere, so
        // the state machine is driven by hand. The selections are taken before
        // the asynchronous find starts, and really belong to this document, so
        // the identity check in findDidMatch passes them.
        forwarder.sink = nil
        let hit = document.findString("alpha", withOptions: [.caseInsensitive])[0]
        let laterHit = document.findString("alpha", withOptions: [.caseInsensitive])[1]

        document.beginFindString("alpha", withOptions: [.caseInsensitive])
        #expect(document.isFinding)

        controller.startFind("omega")
        #expect(controller.isAwaitingCancelledFindEnd)
        #expect(controller.pendingQuery == "omega")
        #expect(controller.lastQuery == "omega")

        // A late hit from the cancelled search must not join the new results.
        controller.findDidMatch(hit)
        #expect(controller.matches.isEmpty)
        #expect(controller.countText == "")

        // The cancelled search's end starts the replacement, and hits are taken
        // again from that moment on.
        controller.findDidEnd()
        #expect(controller.isAwaitingCancelledFindEnd == false)
        #expect(controller.pendingQuery == nil)
        #expect(controller.findInProgress)
        controller.findDidMatch(laterHit)
        #expect(controller.matches.count == 1)
        #expect(controller.countText == "1 found…")
        #expect(delegate.shown == [0])

        document.cancelFindString()
    }

    @Test("The 0.5 s fallback starts the replacement when no end callback arrives")
    func fallbackTimerFires() {
        let document = makeDocument()
        let forwarder = FindForwarder()
        document.delegate = forwarder
        let clock = ManualClock()
        let controller = FindController(document: document, schedule: clock.schedule)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate
        forwarder.sink = nil     // PDFKit's end callback never reaches us

        document.beginFindString("alpha", withOptions: [.caseInsensitive])
        controller.startFind("omega")
        #expect(controller.isAwaitingCancelledFindEnd)
        #expect(controller.pendingQuery == "omega")

        // Still waiting right up to the fallback.
        clock.advance(milliseconds: 499)
        #expect(controller.isAwaitingCancelledFindEnd)

        clock.advance(milliseconds: 1)
        #expect(controller.isAwaitingCancelledFindEnd == false)
        #expect(controller.pendingQuery == nil)
        document.cancelFindString()
    }

    /// The timer the app uses, which the manual clock stands in for elsewhere.
    /// A busy machine can make it late but never early, so only the lower
    /// bound is checked; the upper one is a limit on a test that has failed.
    @Test("The real fallback timer fires, and not before its 0.5 s")
    func realFallbackTimerFires() async {
        let document = makeProbeDocument()
        let controller = FindController(document: document)
        controller.startFind("alpha")
        let armed = ContinuousClock.now
        controller.startFind("beta")
        while controller.isAwaitingCancelledFindEnd, ContinuousClock.now - armed < .seconds(60) {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(ContinuousClock.now - armed >= .milliseconds(500))
        #expect(!controller.isAwaitingCancelledFindEnd)
        #expect(document.started == ["alpha", "beta"])
    }

    @Test("A document swap clears the matches but keeps the query")
    func resetKeepsTheQuery() async {
        let document = makeDocument()
        let forwarder = FindForwarder()
        document.delegate = forwarder
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate
        forwarder.sink = controller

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
        let forwarder = FindForwarder()
        document.delegate = forwarder
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate
        forwarder.sink = controller

        controller.startFind("alpha", suppressFirstScroll: true)
        await settle(controller)
        #expect(controller.matches.count == 24)
        #expect(delegate.shown.isEmpty)             // never scrolled to a match
        #expect(controller.countText == "1 of 24")
    }

    @Test("The running total is batched, and the final count is exact")
    func runningTotalIsBatched() {
        let document = makeProbeDocument()
        let clock = ManualClock()
        let controller = FindController(document: document, schedule: clock.schedule)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate
        let hit = document.firstMatch("alpha")

        controller.startFind("alpha")
        #expect(delegate.counts == [""])
        // A burst of hits inside one batch window reports the first at once and
        // nothing more until the batch runs.
        for _ in 0..<5_000 { controller.findDidMatch(hit) }
        #expect(delegate.counts == ["", "1 found…"])

        clock.advance(milliseconds: 300)
        #expect(controller.countText == "5000 found…")
        #expect(delegate.counts.count == 3)

        // The end sets the exact total even though no batch has run since.
        controller.findDidMatch(hit)
        controller.findDidEnd()
        #expect(controller.countText == "1 of 5001")
        // Stepping after the search has finished still reads exactly.
        controller.showMatch(4)
        #expect(controller.countText == "5 of 5001")
        // The batch armed by the last hit lands after the end and changes nothing.
        let settled = delegate.counts.count
        clock.advance(milliseconds: 300)
        #expect(delegate.counts.count == settled)
        #expect(controller.countText == "5 of 5001")
    }

    // MARK: Cancellation, replaced documents and stale timers (BUG-002)

    @Test("A cancellation end starts the replacement once without reporting no matches",
          arguments: [false, true])
    func replacementStartsAtCancellationEnd(synchronous: Bool) {
        let document = makeProbeDocument()
        let staleHit = document.firstMatch("alpha")
        let newHit = document.firstMatch("beta")
        let clock = ManualClock()
        let controller = FindController(document: document, schedule: clock.schedule)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate
        document.onCancel = { [weak controller] in
            MainActor.assumeIsolated {
                guard let controller else { return }
                #expect(controller.isAwaitingCancelledFindEnd)
                #expect(controller.pendingQuery == "beta")
                controller.findDidMatch(staleHit)
                #expect(controller.matches.isEmpty)
                if synchronous {
                    controller.findDidEnd(in: document)
                    // Nothing starts inside the cancel: PDFKit would drop it.
                    #expect(document.started == ["alpha"])
                    #expect(controller.isAwaitingCancelledFindEnd)
                }
            }
        }
        defer { document.onCancel = nil }

        controller.search("alpha")
        controller.search("beta")
        #expect(document.droppedBegins.isEmpty)
        if synchronous {
            // The replacement began as soon as the cancel returned.
            controller.findDidMatch(newHit)
        } else {
            #expect(document.started == ["alpha"])
            #expect(controller.isAwaitingCancelledFindEnd)
            #expect(controller.findInProgress)
            #expect(controller.countText == "")
            controller.findDidMatch(staleHit)
            #expect(controller.matches.isEmpty)
            controller.findDidEnd(in: document)
            controller.findDidMatch(newHit)
        }
        #expect(document.started == ["alpha", "beta"])
        #expect(document.cancelCount == 1)
        #expect(!controller.isAwaitingCancelledFindEnd)
        #expect(controller.pendingQuery == nil)
        #expect(controller.lastQuery == "beta")
        #expect(controller.findInProgress)
        #expect(controller.matches.count == 1)
        #expect(controller.countText == "1 found…")
        #expect(!delegate.counts.contains("No matches"))
        #expect(delegate.updates.allSatisfy { $0.inProgress })

        // Past the fallback deadline, the replacement is still the same search
        // with the same result, rather than a second begin or a renewed wait.
        clock.advance(milliseconds: 800)
        #expect(document.started == ["alpha", "beta"])
        #expect(!controller.isAwaitingCancelledFindEnd)
        #expect(controller.pendingQuery == nil)
        #expect(controller.findInProgress)
        #expect(controller.matches.count == 1)
        #expect(controller.countText == "1 found…")
        #expect(!delegate.counts.contains("No matches"))
    }

    /// The only test here that lets PDFKit run the replacement itself. The
    /// probe document cannot stand in for it: a search begun from inside
    /// `cancelFindString()` is accepted by PDFKit and then never runs, which a
    /// fake that merely records the call does not show.
    @Test("A real PDFKit search replaced while it is running still finishes with its matches")
    func realReplacementFinishes() async {
        let document = makeTextPDF(pages: (0..<120).map { page in
            "alpha beta alpha gamma page \(page) omega"
        })
        let forwarder = FindForwarder()
        document.delegate = forwarder
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate
        forwarder.sink = controller

        controller.startFind("alph")
        #expect(document.isFinding)
        // No run-loop turn in between, so PDFKit is still searching for the
        // first query when the second arrives: the path a typed query takes.
        controller.startFind("omega")
        await settle(controller)

        #expect(controller.findInProgress == false)
        #expect(document.isFinding == false)
        #expect(controller.lastQuery == "omega")
        #expect(controller.matches.count == 120)
        #expect(controller.countText == "1 of 120")
        if document.isFinding { document.cancelFindString() }
    }

    @Test("A missing cancellation end starts the replacement once at the fallback")
    func replacementStartsWithoutCancellationEnd() {
        let document = makeProbeDocument()
        let staleHit = document.firstMatch("alpha")
        let clock = ManualClock()
        let controller = FindController(document: document, schedule: clock.schedule)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate

        controller.search("alpha")
        controller.search("beta")
        controller.findDidMatch(staleHit)
        #expect(controller.matches.isEmpty)
        #expect(controller.countText == "")
        clock.advance(milliseconds: 499)
        #expect(document.started == ["alpha"])
        #expect(controller.isAwaitingCancelledFindEnd)
        #expect(controller.pendingQuery == "beta")

        clock.advance(milliseconds: 1)
        #expect(document.started == ["alpha", "beta"])
        #expect(document.cancelCount == 1)
        #expect(!controller.isAwaitingCancelledFindEnd)
        #expect(controller.pendingQuery == nil)
        #expect(controller.findInProgress)
        #expect(controller.countText == "")
        #expect(!delegate.counts.contains("No matches"))
        #expect(delegate.updates.isEmpty)
    }

    @Test("Three rapid queries preserve only the latest search state",
          arguments: [false, true])
    func threeRapidQueries(synchronous: Bool) {
        let document = makeProbeDocument()
        let clock = ManualClock()
        let controller = FindController(document: document, schedule: clock.schedule)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate
        if synchronous {
            document.onCancel = { [weak controller] in
                MainActor.assumeIsolated { controller?.findDidEnd(in: document) }
            }
        }
        defer { document.onCancel = nil }

        controller.search("alpha")
        controller.search("beta")
        controller.search("gamma")
        if !synchronous {
            #expect(document.started == ["alpha"])
            #expect(controller.pendingQuery == "gamma")
            controller.findDidEnd(in: document)
        }
        let expected = synchronous ? ["alpha", "beta", "gamma"] : ["alpha", "gamma"]
        #expect(document.started == expected)
        #expect(document.cancelCount == (synchronous ? 2 : 1))
        #expect(controller.lastQuery == "gamma")
        #expect(controller.findInProgress)
        #expect(controller.pendingQuery == nil)
        #expect(!controller.isAwaitingCancelledFindEnd)
        #expect(!delegate.counts.contains("No matches"))
        #expect(delegate.updates.isEmpty)

        clock.advance(milliseconds: 800)
        #expect(document.started == expected)
        #expect(controller.findInProgress)
        #expect(controller.countText == "")
        #expect(controller.pendingQuery == nil)
        #expect(!controller.isAwaitingCancelledFindEnd)
    }

    @Test("Closing during query replacement drops the pending query and late results")
    func stopDropsPendingQueryAndLateResults() {
        let document = makeProbeDocument()
        let hit = document.firstMatch("alpha")
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate
        controller.startFind("alpha")
        controller.startFind("beta")
        #expect(controller.pendingQuery == "beta")
        let clears = delegate.clears
        let counts = delegate.counts
        let steps = delegate.stepStates

        controller.stop()
        controller.findDidEnd(in: document)
        controller.findDidEnd()
        controller.findDidMatch(hit)
        // An empty selection must not pass the identity check just because
        // both its page's document and the controller's document are nil.
        controller.findDidMatch(PDFSelection(document: document))

        #expect(document.started == ["alpha"])
        #expect(controller.pendingQuery == nil)
        #expect(!controller.isAwaitingCancelledFindEnd)
        #expect(!controller.findInProgress)
        #expect(controller.document == nil)
        #expect(controller.delegate == nil)
        #expect(controller.matches.isEmpty)
        #expect(controller.countText == "")
        #expect(delegate.shown.isEmpty && delegate.updates.isEmpty)
        #expect(delegate.clears == clears)
        #expect(delegate.counts == counts)
        #expect(delegate.stepStates == steps)
    }

    @Test("Closing retires the pending query even if PDFKit never reports its end")
    func stopRetiresCancellationFallback() {
        let document = makeProbeDocument()
        let clock = ManualClock()
        let controller = FindController(document: document, schedule: clock.schedule)
        controller.startFind("alpha")
        controller.startFind("beta")
        controller.stop()

        clock.advance(milliseconds: 800)
        #expect(document.started == ["alpha"])
        #expect(controller.pendingQuery == nil)
        #expect(!controller.isAwaitingCancelledFindEnd)
        #expect(!controller.findInProgress)
    }

    @Test("Closing ignores synchronous cancellation callbacks and queued highlight updates",
          arguments: [false, true])
    func stopIgnoresReentrantCancellation(pendingReplacement: Bool) {
        let document = makeProbeDocument()
        let hit = document.firstMatch("alpha")
        let clock = ManualClock()
        let controller = FindController(document: document, schedule: clock.schedule)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate
        controller.startFind("alpha")
        controller.findDidMatch(hit)
        controller.findDidMatch(hit)
        if pendingReplacement {
            // PDFKit may still report a cancelled search as running until its
            // end arrives, so closing must cancel again with beta still queued.
            document.cancellationEndsFinding = false
            controller.startFind("beta")
            #expect(controller.pendingQuery == "beta")
        }
        let shown = delegate.shown
        let updates = delegate.updates.count
        let counts = delegate.counts
        let clears = delegate.clears
        let steps = delegate.stepStates
        document.onCancel = { [weak controller] in
            MainActor.assumeIsolated {
                guard let controller else { return }
                #expect(controller.document == nil)
                #expect(controller.pendingQuery == nil)
                #expect(!controller.isAwaitingCancelledFindEnd)
                #expect(!controller.findInProgress)
                controller.findDidEnd()
                controller.findDidMatch(hit)
            }
        }
        defer { document.onCancel = nil }

        controller.stop()
        #expect(document.cancelCount == (pendingReplacement ? 2 : 1))
        clock.advance(milliseconds: 300)
        #expect(controller.matches.isEmpty)
        #expect(controller.countText == "")
        #expect(delegate.shown == shown)
        #expect(delegate.updates.count == updates)
        #expect(delegate.counts == counts)
        #expect(delegate.clears == clears)
        #expect(delegate.stepStates == steps)
    }

    @Test("Clearing the field during a pending cancellation clears the queue too")
    func clearingDuringCancellationDropsThePendingQuery() async {
        let document = makeProbeDocument()
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate

        controller.startFind("alpha")
        #expect(document.started == ["alpha"])

        // "beta" cancels "alpha" and queues itself behind its end callback.
        controller.startFind("beta")
        #expect(controller.isAwaitingCancelledFindEnd)
        #expect(controller.pendingQuery == "beta")
        #expect(document.cancelCount == 1)

        // The reader clears the field before that end arrives. isFinding is
        // already false, so the old code fell straight through to beginFind("")
        // and left "beta" queued.
        controller.startFind("")
        #expect(controller.pendingQuery == "")
        #expect(controller.lastQuery == "")
        #expect(controller.findInProgress == false)

        controller.findDidEnd(in: document)
        #expect(controller.isAwaitingCancelledFindEnd == false)
        #expect(controller.pendingQuery == nil)
        #expect(controller.findInProgress == false)
        #expect(controller.matches.isEmpty)
        #expect(controller.countText == "")
        // "beta" never ran.
        #expect(document.started == ["alpha"])
    }

    @Test("Repeated edits during a pending cancellation start only the last one")
    func onlyTheLastEditStarts() async {
        let document = makeProbeDocument()
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate

        controller.startFind("alpha")
        controller.startFind("be")
        controller.startFind("bet")
        controller.startFind("beta")
        #expect(controller.pendingQuery == "beta")
        // One cancellation, not one per edit: the search was already cancelled.
        #expect(document.cancelCount == 1)

        controller.findDidEnd(in: document)
        #expect(document.started == ["alpha", "beta"])
        #expect(controller.lastQuery == "beta")
        #expect(controller.findInProgress)
    }

    @Test("The fallback timer of a cancellation that was reset cannot fire into the next one")
    func staleFallbackTimerIsRetired() {
        let document = makeProbeDocument()
        let replacement = makeProbeDocument()
        let clock = ManualClock()
        let controller = FindController(document: document, schedule: clock.schedule)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate

        controller.startFind("alpha")
        controller.startFind("beta")            // arms fallback #1, due in 0.5 s
        #expect(controller.isAwaitingCancelledFindEnd)

        // A Markdown reload swaps the document out from under the wait.
        controller.reset(for: replacement)
        #expect(controller.isAwaitingCancelledFindEnd == false)

        // 0.4 s in, a fresh search on the replacement is cancelled in its turn,
        // so the controller is waiting again when fallback #1 comes due.
        clock.advance(milliseconds: 400)
        controller.startFind("gamma")
        controller.startFind("delta")           // arms fallback #2, due at 0.9 s
        #expect(controller.pendingQuery == "delta")

        // 0.6 s: fallback #1 has come and gone and must have done nothing.
        clock.advance(milliseconds: 200)
        #expect(controller.isAwaitingCancelledFindEnd)
        #expect(controller.pendingQuery == "delta")
        #expect(replacement.started == ["gamma"])

        // 1.1 s: fallback #2, the one that belongs to this wait, has run.
        clock.advance(milliseconds: 500)
        #expect(controller.isAwaitingCancelledFindEnd == false)
        #expect(replacement.started == ["gamma", "delta"])
    }

    @Test("A match from a replaced document is dropped")
    func staleMatchIsDropped() async {
        let document = makeProbeDocument()
        let replacement = makeProbeDocument()
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate

        let staleHit = document.firstMatch("alpha")
        controller.startFind("alpha")
        controller.reset(for: replacement)
        controller.startFind("alpha")

        // The old document's search reports a hit after the swap.
        controller.findDidMatch(staleHit)
        #expect(controller.matches.isEmpty)
        #expect(delegate.shown.isEmpty)         // nothing asked the view to navigate

        // The replacement's own hit is taken.
        controller.findDidMatch(replacement.firstMatch("alpha"))
        #expect(controller.matches.count == 1)
        #expect(delegate.shown == [0])
    }

    @Test("An end from a replaced document does not finish the new search")
    func staleEndIsDropped() async {
        let document = makeProbeDocument()
        let replacement = makeProbeDocument()
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate

        controller.startFind("alpha")
        controller.reset(for: replacement)
        controller.startFind("alpha")
        #expect(controller.findInProgress)

        controller.findDidEnd(in: document)
        #expect(controller.findInProgress)      // still running against the new one
        #expect(controller.countText == "")

        controller.findDidEnd(in: replacement)
        #expect(controller.findInProgress == false)
        #expect(controller.countText == "No matches")
    }

    @Test("A stale end cannot release a pending query either")
    func staleEndDoesNotReleaseThePendingQuery() async {
        let document = makeProbeDocument()
        let other = makeProbeDocument()
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate

        controller.startFind("alpha")
        controller.startFind("beta")
        #expect(controller.isAwaitingCancelledFindEnd)

        controller.findDidEnd(in: other)
        #expect(controller.isAwaitingCancelledFindEnd)
        #expect(controller.pendingQuery == "beta")
        #expect(document.started == ["alpha"])

        controller.findDidEnd(in: document)
        #expect(document.started == ["alpha", "beta"])
    }

    @Test("Stepping while the search is still running leaves it alone")
    func steppingDuringASearchDoesNotRestartIt() async {
        let document = makeDocument()
        let forwarder = FindForwarder()
        document.delegate = forwarder
        let controller = FindController(document: document)
        let delegate = FakeFindDelegate()
        controller.delegate = delegate
        forwarder.sink = controller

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
