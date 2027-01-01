import Foundation
import PDFKit

/// What a `FindController` needs from whatever is showing the document. Every
/// method is called on the main actor, synchronously, at exactly the point the
/// window controller used to do the work itself.
@MainActor
public protocol FindControllerDelegate: AnyObject {
    /// Drop every trace of the previous search from the view: the highlight
    /// arrays, PDFKit's `highlightedSelections`, and its *current selection* --
    /// in light mode the current match is PDFKit's own selection, and nothing
    /// else ever clears it.
    func findControllerDidClear(_ controller: FindController)

    /// Whether a match counts. iOS leaves out text its print path left where it
    /// cannot be seen. Asked once per match, before anything is told of it.
    func findController(_ controller: FindController, accepts selection: PDFSelection) -> Bool

    /// The match set (or the current index) changed: re-apply the highlights.
    func findController(_ controller: FindController,
                        didUpdate matches: [PDFSelection],
                        current: Int,
                        inProgress: Bool)

    /// Scroll to `selection` and mark it as the current match.
    func findController(_ controller: FindController,
                        show selection: PDFSelection,
                        at index: Int)

    /// Whether stepping through matches is possible right now.
    func findController(_ controller: FindController, canStep: Bool)

    /// `countText` changed.
    func findControllerCountDidChange(_ controller: FindController)
}

extension FindControllerDelegate {
    public func findController(_ controller: FindController,
                               accepts selection: PDFSelection) -> Bool { true }
}

/// Incremental find over a `PDFDocument`.
///
/// The pages are searched here (`PageTextSearch`) and not by PDFKit's
/// `beginFindString`, which cannot match part of a ligature. The pacing is
/// PDFKit's own: on the main thread, where PDFKit's objects belong, one page
/// (or one batch of a dense page) per turn in the default run-loop mode. So hits show as they are
/// found, events are handled between pages, and the search stands still while
/// the reader is scrolling or has a menu open.
///
/// Every search has a token. Starting, clearing or resetting retires it, and a
/// turn that comes due with a retired token does nothing: a replaced search
/// delivers nothing more, and the new one waits for nothing.
@MainActor
public final class FindController {

    public weak var delegate: FindControllerDelegate?
    /// The document being searched. Held weakly: the window controller owns it,
    /// and a Markdown reload replaces it underneath us.
    public weak var document: PDFDocument?

    public private(set) var matches: [PDFSelection] = []
    public private(set) var matchIndex = 0
    public private(set) var findInProgress = false
    public private(set) var lastQuery = ""

    /// The hit-count readout. Deliberately a stored property rather than
    /// something computed from the state above: the label is blank for the
    /// moment between starting a search and its first hit, and blank again
    /// while a document swap is in flight, and neither of those is expressible
    /// as a function of (query, matches, inProgress) alone.
    public private(set) var countText = ""

    /// Set while re-running a find after the document was swapped underneath us:
    /// the first match must not steal the reading position we just restored.
    private var suppressFirstMatchScroll = false
    private var highlightRefreshPending = false
    /// Identifies the search that is running. See the note on the class.
    private var searchToken = 0

    /// Reassigning the highlight array per match is quadratic on large
    /// documents, so hits after the first are batched onto this, and so is the
    /// running total in `countText`.
    private static let highlightBatchDelay: TimeInterval = 0.15

    /// Runs a closure on the main actor after a delay. The batch timer goes
    /// through it, so a test can move time itself. A test that slept instead
    /// could wake after a timer due later than it: a sleeping task resumes
    /// through Swift's shared pool of threads, which other tests can fill,
    /// and the main queue's timers do not.
    typealias Scheduler = @MainActor (_ delay: TimeInterval,
                                      _ work: @escaping @MainActor @Sendable () -> Void) -> Void
    private let schedule: Scheduler

    /// Runs a closure on a later turn of the main run loop: the next page.
    typealias NextTurn = @MainActor (_ work: @escaping @MainActor @Sendable () -> Void) -> Void
    private let nextTurn: NextTurn

    public convenience init(document: PDFDocument? = nil) {
        self.init(document: document, schedule: { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { work() }
        }, nextTurn: { work in
            // When the run loop has nothing else to do, after it has drawn, and
            // in the default mode only: all as PDFKit's search does it. (Run
            // loop blocks run twice a turn, which doubled an event's wait.)
            let idle = CFRunLoopObserverCreateWithHandler(
                nil, CFRunLoopActivity.beforeWaiting.rawValue, false, .max
            ) { _, _ in MainActor.assumeIsolated { work() } }
            CFRunLoopAddObserver(CFRunLoopGetMain(), idle, .defaultMode)
            CFRunLoopWakeUp(CFRunLoopGetMain())
        })
    }

    init(document: PDFDocument?, schedule: @escaping Scheduler, nextTurn: @escaping NextTurn) {
        self.document = document
        self.schedule = schedule
        self.nextTurn = nextTurn
    }

    // MARK: Starting and stopping

    /// The search field's action. `NSSearchField` sends it for every edit and
    /// again when editing ends -- a click into the document, say -- with the
    /// same text as before. Restarting the search for an unchanged query would
    /// scroll the reader back to the first match; so an unchanged query is a
    /// no-op, and only a different one starts a find. Returns whether it did.
    @discardableResult
    public func search(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != lastQuery else { return false }
        startFind(trimmed)
        return true
    }

    public func startFind(_ query: String, suppressFirstScroll: Bool = false) {
        suppressFirstMatchScroll = suppressFirstScroll
        matches.removeAll()
        matchIndex = 0
        delegate?.findController(self, canStep: false)
        delegate?.findControllerDidClear(self)

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        lastQuery = trimmed
        findInProgress = !trimmed.isEmpty
        setCountText("")

        // Whatever was running is over, whether or not another search begins.
        searchToken &+= 1
        guard findInProgress, let document else { return }
        searchPage(0, of: document, token: searchToken)
    }

    /// One continuous page can contain the whole document. Yield between
    /// batches of PDFKit selections so the first hit and cancellation need
    /// not wait for thousands of them. ArraySlice keeps the ranges in place.
    private func searchPage(_ index: Int, of document: PDFDocument, token: Int,
                            remaining: ArraySlice<NSRange>? = nil) {
        nextTurn { [weak self, weak document] in
            guard let self, let document,
                  document === self.document, token == self.searchToken else { return }
            guard index < document.pageCount else {
                self.findDidEnd()
                return
            }
            autoreleasepool {
                if let page = document.page(at: index) {
                    let ranges = remaining ?? self.matchRanges(on: page)
                    let batch = ranges.prefix(64)
                    for range in batch {
                        if let hit = page.selection(for: range) { self.findDidMatch(hit) }
                        // Showing a hit can start a different query.
                        guard token == self.searchToken else { return }
                    }
                    if batch.count < ranges.count {
                        self.searchPage(index, of: document, token: token,
                                        remaining: ranges.dropFirst(batch.count))
                        return
                    }
                }
                self.searchPage(index + 1, of: document, token: token)
            }
        }
    }

    private func matchRanges(on page: PDFPage) -> ArraySlice<NSRange> {
        guard let text = page.string else { return [] }
        return PageTextSearch(text).ranges(of: lastQuery, options: Self.searchOptions)[...]
    }

    /// Case- and accent-blind, so "cafe" finds "Café" and "Cafe" alike, and
    /// "café" finds the plain spelling too.
    nonisolated static let searchOptions: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    /// Retire all search work when the reader closes. Detach the view before
    /// resetting so the reset does not update it.
    public func stop() {
        delegate = nil
        reset(for: nil)
    }

    /// A new document is taking the old one's place. Every `PDFSelection` we
    /// hold points into the document about to go away, so the whole match set
    /// goes with it -- but `lastQuery` stays, because the search is re-run
    /// against the replacement once it is installed.
    public func reset(for replacement: PDFDocument?) {
        searchToken &+= 1
        document = replacement
        matches.removeAll()
        matchIndex = 0
        findInProgress = false
        delegate?.findControllerDidClear(self)
        delegate?.findController(self, canStep: false)
        setCountText("")
    }

    // MARK: Results

    private func findDidMatch(_ selection: PDFSelection) {
        guard delegate?.findController(self, accepts: selection) ?? true else { return }
        matches.append(selection)
        // Show the first hit immediately; the rest arrive asynchronously and
        // appear within ~150 ms of being found rather than only at the end.
        if matches.count == 1 {
            if suppressFirstMatchScroll {
                // Re-running the query after a reload: light the matches up but
                // stay where the reader was.
                suppressFirstMatchScroll = false
            } else {
                showMatch(0)
            }
            notifyMatchesChanged()
            // Stepping is useful as soon as there is something to step through;
            // it wraps over the results found so far.
            delegate?.findController(self, canStep: true)
            setCountText("1 found…")
        } else {
            // The running total rides the same batch as the highlights: a
            // search with tens of thousands of hits would otherwise relay out
            // the count labels once per hit. `findDidEnd` sets the exact total.
            scheduleHighlightRefresh()
        }
    }

    private func findDidEnd() {
        findInProgress = false
        notifyMatchesChanged()
        updateSearchCount()
    }

    private func scheduleHighlightRefresh() {
        guard !highlightRefreshPending else { return }
        highlightRefreshPending = true
        schedule(Self.highlightBatchDelay) { [weak self] in
            guard let self else { return }
            self.highlightRefreshPending = false
            // findDidEnd has already applied the final set and the exact count
            // if the search is over. A batch armed by a search that has since
            // been replaced can land before the new one's first hit; an empty
            // match set must leave the readout blank, not say "0 found".
            guard self.findInProgress else { return }
            self.notifyMatchesChanged()
            if !self.matches.isEmpty { self.setCountText("\(self.matches.count) found…") }
        }
    }

    // MARK: Stepping

    /// Move `delta` matches, wrapping. A change in the field starts a new
    /// search even if the field's delayed action has not arrived. ⌘G pressed
    /// before the first hit of a large document arrives must wait for it, not
    /// cancel it and start over. Returns false when the query has already been
    /// searched for and came up empty, which is the caller's cue to beep.
    @discardableResult
    public func step(by delta: Int, query: String) -> Bool {
        if search(query) { return true }
        guard !matches.isEmpty else { return findInProgress || lastQuery.isEmpty }
        showMatch(matchIndex + delta)
        return true
    }

    public func showMatch(_ index: Int) {
        guard !matches.isEmpty else { return }
        let count = matches.count
        matchIndex = ((index % count) + count) % count
        delegate?.findController(self, show: matches[matchIndex], at: matchIndex)
        if !findInProgress { updateSearchCount() }
    }

    // MARK: Readout

    /// "K of N" once a search has finished, "No matches" when it found nothing,
    /// blank when there is no query. Left alone while a search is still running
    /// -- `findDidMatch` and the highlight batch show the running total there.
    private func updateSearchCount() {
        delegate?.findController(self, canStep: !matches.isEmpty)
        guard !lastQuery.isEmpty else {
            setCountText("")
            return
        }
        if findInProgress {
            setCountText("\(matches.count) found…")
        } else if matches.isEmpty {
            setCountText("No matches")
        } else {
            setCountText("\(matchIndex + 1) of \(matches.count)")
        }
    }

    private func setCountText(_ text: String) {
        countText = text
        delegate?.findControllerCountDidChange(self)
    }

    private func notifyMatchesChanged() {
        delegate?.findController(self, didUpdate: matches, current: matchIndex,
                                 inProgress: findInProgress)
    }
}
