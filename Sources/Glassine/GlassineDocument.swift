import AppKit
import GlassineCore
import PDFKit
import UniformTypeIdentifiers

extension Notification.Name {
    /// Posted by a GlassineDocument (as `object`) once a new PDFDocument has taken
    /// the place of the old one -- the first Markdown render, a reload after the
    /// file changed on disk, or a typography change. `userInfo["initial"]` is
    /// true for the first render of a window.
    static let glassineDocumentDidReplacePDF = Notification.Name("GlassineDocumentDidReplacePDF")
    static let glassineHighlightsDidChange = Notification.Name("GlassineHighlightsDidChange")
}

/// NSDocument wrapping an annotatable PDF or read-only Markdown. NSDocument gives us Finder
/// integration, Open Recent, the title-bar proxy icon, and one-window-per-file
/// semantics for free.
///
/// Two kinds of file end up in the same PDFDocument slot. A `.pdf` is opened
/// directly. A `.markdown` file is converted to HTML and typeset into a real
/// paginated PDF by `MarkdownRenderer`, so everything downstream -- tabs, dark
/// mode, find, position memory, printing -- works without knowing the
/// difference. Because typesetting is asynchronous, the first Markdown render
/// is just "reload #0": the window opens empty and fills a fraction of a second
/// later through the same path a file-change reload uses.
@objc(GlassineDocument)
final class GlassineDocument: NSDocument, PDFDocumentDelegate {

    enum Kind {
        case pdf
        case markdown
    }

    /// macOS does not declare this in CoreTypes, so Glassine imports it (see
    /// UTImportedTypeDeclarations in Info.plist).
    static let markdownType = UTType(importedAs: "net.daringfireball.markdown",
                                     conformingTo: .plainText)

    private static let markdownExtensions: Set<String> =
        ["md", "markdown", "mdown", "mkdn", "mkd", "mdwn"]

    private(set) var kind: Kind = .pdf
    private(set) var pdf: PDFDocument?
    weak var findSink: FindSink?

    // Markdown state. The decode/convert/headings/word-count half lives in
    // Core; this class keeps the NSDocument shell around it.
    private var content: MarkdownContent?
    private var styling = MarkdownStyling.current
    /// A failed refresh leaves the last good PDF on screen. Identical bytes
    /// from a later save still need a retry until a new render succeeds.
    private var renderNeedsRetry = false
    /// Injectable for document lifecycle tests; normal rendering uses the
    /// app-wide typesetter, created only when a Markdown document needs it.
    var markdownTypesetter: MarkdownTypesetter?
    /// Word count of the Markdown behind the current render; nil for a PDF.
    /// The window shows it as its subtitle.
    var markdownStats: MarkdownStats? { content?.stats }
    /// True while the PDF on screen is a Markdown document laid out as one tall
    /// page: the reader's indicator then shows reading progress as a percentage,
    /// because "1 of 1" would say nothing.
    private(set) var isContinuousMarkdown = false
    private var watcher: FileWatcher?
    /// Reloads, in order: two saves in quick succession are two conversions
    /// racing on a concurrent queue, and without this the slower one could
    /// overwrite the newer revision (and then start a render carrying a newer
    /// generation, so the render guard could not catch it either).
    private var reloader: MarkdownReloader?
    /// Bumped for every render; a completion whose generation is stale is dropped.
    private var renderGeneration = 0
    private var observingPrefs = false
    // NSDocumentController creates a new instance when reopening a closed file.
    // A retained export completion must not reactivate this reader.
    private var isClosed = false
    /// Where the reader is, as an outline entry, recorded just before a
    /// re-render and handed to the window once the replacement is installed. A
    /// page index and a point mean nothing across a re-typesetting that moved
    /// every page break -- or, going Pages → Continuous, collapsed them all into
    /// one page.
    private var pendingAnchor: ReadingAnchor?
    /// Identifies this document to the renderer's job queue, so a second render
    /// of the same file supersedes one still waiting.
    private let renderKey = UUID().uuidString

    private var pendingHighlightSave: DispatchWorkItem?
    private var highlightSaveInProgress = false
    private var pdfSavesInProgress = 0
    /// An author name has been added to highlights since the last write. Kept
    /// apart from NSDocument's change count, which must keep matching the undo
    /// stack: counting the name as a change would let undoing an already saved
    /// highlight bring the count to zero, and the undo would never be saved.
    private var authorStampUnsaved = false
    private var highlightSaveCompletions: [(Error?) -> Void] = []
    private var pdfSourceByteCount = 0
    /// The exact bytes behind the PDF now displayed; nil for Markdown and once
    /// Glassine's own save has rewritten the file (the file then holds a PDFKit
    /// serialisation of the in-memory document, which export reproduces).
    /// PDFDocument(data:) already holds this same Data, so keeping it costs no
    /// second copy.
    private var pdfSourceBytes: Data?
    /// The revision last read or saved, independent of the watcher's event
    /// baseline. Capture it ourselves: read(from:) runs before NSDocument has
    /// finished updating fileModificationDate, and a move can adopt a watcher
    /// baseline before an outside revision was displayed.
    private var pdfSourceSignature: PDFSourceSignature?

    private struct PDFSourceSignature: Equatable {
        let size: Int64
        let modified: TimeInterval

        init?(url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            size = Int64(info.st_size)
            modified = TimeInterval(info.st_mtimespec.tv_sec)
                + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
        }
    }
    private(set) var hasSignatureFields = false
    var highlightPageCache: [ObjectIdentifier: [SavedHighlight]] = [:]
    /// Whether any page holds a highlight, once someone has asked. Menu
    /// validation runs every time a menu opens and must not walk every page's
    /// annotations; adding, removing and rereading highlights reset it.
    var cachedHasHighlights: Bool?
    /// The same for annotations of any kind that name an author.
    var cachedHasAuthorNames: Bool?

    override class var autosavesInPlace: Bool { false }
    override class var preservesVersions: Bool { false }
    override class var autosavesDrafts: Bool { false }
    override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool { true }

    deinit {
        pendingHighlightSave?.cancel()
        watcher?.stop()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: Reading

    private static func kind(forType typeName: String, url: URL) -> Kind {
        if let type = UTType(typeName) {
            if type.conforms(to: .pdf) { return .pdf }
            if type == markdownType || type.conforms(to: markdownType) { return .markdown }
        }
        // LaunchServices sometimes hands over a plain-text type (or the raw
        // extension) for Markdown, so fall back to the file name.
        return markdownExtensions.contains(url.pathExtension.lowercased()) ? .markdown : .pdf
    }

    /// True for a file this reader can open. Used where there is no type name to
    /// go on, such as a file dropped on the Recents window.
    static func canOpen(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "pdf" || markdownExtensions.contains(ext)
    }

    override func read(from url: URL, ofType typeName: String) throws {
        kind = Self.kind(forType: typeName, url: url)
        switch kind {
        case .pdf:
            // Own the backing bytes: safe-save replaces the file, and a sync
            // client or network volume must not invalidate PDFKit's lazy reads.
            // Capture the revision first so a rewrite during the read cannot
            // be claimed as the revision we just loaded.
            let signature = PDFSourceSignature(url: url)
            let bytes = try Data(contentsOf: url)
            guard let document = PDFDocument(data: bytes) else {
                throw NSError(
                    domain: NSCocoaErrorDomain,
                    code: NSFileReadCorruptFileError,
                    userInfo: [
                        NSURLErrorKey: url,
                        NSLocalizedDescriptionKey: "\(url.lastPathComponent) could not be opened as a PDF."
                    ]
                )
            }
            document.delegate = self
            pdfSourceByteCount = bytes.count
            pdfSourceBytes = bytes
            pdfSourceSignature = signature
            pdf = document
            highlightPageCache.removeAll()
            cachedHasHighlights = nil
            cachedHasAuthorNames = nil
            authorStampUnsaved = false
            hasSignatureFields = Self.containsSignatureFields(in: document)
        case .markdown:
            // Only text work here; `pdf` stays nil until the renderer finishes.
            content = try MarkdownDocumentModel.content(of: try Data(contentsOf: url), url: url)
        }
        // Not noted in Recents here: revert and every outside rewrite come
        // through read too, and are not opens. See makeWindowControllers.
    }

    override func revert(toContentsOf url: URL, ofType typeName: String) throws {
        try super.revert(toContentsOf: url, ofType: typeName)
        pendingHighlightSave?.cancel()
        pendingHighlightSave = nil
        // NSDocument has already cleared the change count and undo stack.
        if kind == .pdf {
            NotificationCenter.default.post(name: .glassineDocumentDidReplacePDF,
                                            object: self, userInfo: ["initial": false])
        }
    }

    // MARK: Saving highlights

    func scheduleHighlightSave() {
        guard !isClosed else { return }
        pendingHighlightSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.flushHighlights { [weak self] error in
                if let error { self?.presentError(error) }
            }
        }
        pendingHighlightSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// Saves at once rather than after the usual pause: the change count does
    /// not show this edit, so nothing else would hold a close for it.
    func saveAuthorStamp() {
        guard !isClosed else { return }
        authorStampUnsaved = true
        flushHighlights { [weak self] error in
            if let error { self?.presentError(error) }
        }
    }

    /// Used by the debounce, Command-S and close review. NSDocument still owns
    /// change tracking, undo and coordinated safe writes, but never Versions.
    func flushHighlights(completion: @escaping (Error?) -> Void) {
        pendingHighlightSave?.cancel()
        pendingHighlightSave = nil
        highlightSaveCompletions.append(completion)
        guard !highlightSaveInProgress else { return }
        guard kind == .pdf, isDocumentEdited || authorStampUnsaved else {
            finishHighlightSave(error: nil)
            return
        }
        guard let url = fileURL else {
            finishHighlightSave(error: NSError(domain: NSCocoaErrorDomain,
                code: NSFileWriteInvalidFileNameError,
                userInfo: [NSLocalizedDescriptionKey: "This PDF has no location to save to."]))
            return
        }
        // Another program may be rewriting the file: the watcher hears nothing
        // until a writer stops, so the debounce can fire first. The file on
        // disk wins, as in a watcher reload. If the new revision cannot be read
        // yet (half written), nothing is saved and the highlights stay unsaved
        // until the writer's next event reloads it; a close then reviews them.
        // A missing file is left to the save, as before: it either fails with
        // an error or recreates the file, and a writer still writes after it.
        if let current = PDFSourceSignature(url: url), current != pdfSourceSignature {
            MainActor.assumeIsolated { reloadPDFFromDisk() }
            finishHighlightSave(error: nil)
            return
        }
        highlightSaveInProgress = true
        save(to: url, ofType: UTType.pdf.identifier, for: .saveOperation) { [self] error in
            highlightSaveInProgress = false
            if error == nil && (isDocumentEdited || authorStampUnsaved) && !isClosed {
                // If a queued user action changed the document during a save,
                // a close request must wait until those changes are saved too.
                flushHighlights { _ in }
            } else {
                finishHighlightSave(error: error)
            }
        }
    }

    private func finishHighlightSave(error: Error?) {
        let completions = highlightSaveCompletions
        highlightSaveCompletions.removeAll()
        for completion in completions { completion(error) }
    }

    override func save(_ sender: Any?) {
        guard kind == .pdf, fileURL != nil else { super.save(sender); return }
        flushHighlights { [weak self] error in
            if let error { self?.presentError(error) }
        }
    }

    override func save(to url: URL, ofType typeName: String,
                       for saveOperation: NSDocument.SaveOperationType,
                       completionHandler: @escaping (Error?) -> Void) {
        pdfSavesInProgress += 1
        // Cleared before the bytes are made, so a name added while the write
        // is still finishing is seen as unsaved.
        let stampPending = authorStampUnsaved
        authorStampUnsaved = false
        super.save(to: url, ofType: typeName, for: saveOperation) { [self] error in
            pdfSavesInProgress -= 1
            if error != nil && stampPending { authorStampUnsaved = true }
            // Save As also writes our own PDF and changes fileURL before this
            // completion. Do not mistake that URL change for an outside edit,
            // or let a save to a former location claim the new file's state.
            if error == nil, !isClosed, kind == .pdf, fileURL == url {
                pdfSourceSignature = PDFSourceSignature(url: url)
                pdfSourceBytes = nil
                watcher?.acceptCurrentState()
                // The copy is now the open document; the original stays where
                // its own open left it.
                if saveOperation == .saveAsOperation {
                    Prefs.noteRecentDocument(url, pageCount: pdf?.pageCount)
                }
                if !isDocumentEdited {
                    pendingHighlightSave?.cancel()
                    pendingHighlightSave = nil
                }
            }
            completionHandler(error)
        }
    }

    override func canClose(withDelegate delegate: Any, shouldClose shouldCloseSelector: Selector?,
                           contextInfo: UnsafeMutableRawPointer?) {
        // This runs BEFORE NSDocument decides to show a Save sheet. Saving in
        // windowWillClose is too late, and would undo an explicit Don't Save.
        flushHighlights { _ in
            super.canClose(withDelegate: delegate, shouldClose: shouldCloseSelector,
                           contextInfo: contextInfo)
        }
    }

    override func makeWindowControllers() {
        guard !isClosed else { return }
        // Once per open, window restoration included; a reload never gets here.
        if let url = fileURL { Prefs.noteRecentDocument(url, pageCount: pdf?.pageCount) }
        addWindowController(ReaderWindowController(document: self))
        startWatching()
        guard kind == .markdown else { return }
        startRender()
        observePrefs()
    }

    // MARK: Markdown rendering

    private func startRender() {
        guard !isClosed, kind == .markdown, let bodyHTML = content?.html else { return }
        // Repeated saves of the same bytes must not duplicate an in-flight
        // render. Only a completed failure makes those bytes retryable.
        renderNeedsRetry = false
        renderGeneration += 1
        let generation = renderGeneration
        let html = MarkdownHTML.page(body: bodyHTML,
                                     title: displayName ?? "",
                                     styling: styling)
        let layout = styling.layout
        let typesetter = markdownTypesetter ?? MarkdownRenderer.shared
        typesetter.render(html: html, baseURL: fileURL, key: renderKey,
                          layout: layout) { [weak self] result in
            guard let self, !self.isClosed, generation == self.renderGeneration else { return }
            // "First" is a fact about the document, not about which event asked
            // for this render: a save or a style change that lands before the
            // opening render has finished supersedes it, and *that* render is
            // then the first successful install -- it has to restore the saved
            // position, and its failure is the one worth reporting.
            let initial = (self.pdf == nil)
            switch result {
            case .success(let rendered):
                self.install(rendered, initial: initial, layout: layout)
            case .failure(let error):
                // Preserve the last good PDF, but allow the next save to retry
                // even when its bytes match the revision that just failed.
                self.renderNeedsRetry = true
                guard initial else { return }
                self.presentError(error)
                self.close()
            }
        }
    }

    /// Note where the reader is, by heading, before a re-render throws the
    /// current pagination away.
    @MainActor
    private func captureAnchor() {
        guard kind == .markdown, pdf != nil else { return }
        pendingAnchor = (windowControllers.first as? ReaderWindowController)?.readingAnchor
    }

    private func install(_ rendered: RenderedMarkdown,
                         initial: Bool,
                         layout: MarkdownLayout) {
        isContinuousMarkdown = (layout == .continuous)
        // The delegate has to be in place before anything asks for a page:
        // PDFKit calls classForPage lazily, and a page vended before this is set
        // would be a plain PDFPage, which cannot draw dark-mode find highlights.
        rendered.document.delegate = self
        MarkdownDocumentModel.applyOutline(content?.headings ?? [], to: rendered.document)
        pdf = rendered.document
        if let url = fileURL,
           let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]) {
            fileModificationDate = values.contentModificationDate
        }
        var info: [AnyHashable: Any] = ["initial": initial]
        if let anchor = pendingAnchor { info["anchor"] = anchor }
        pendingAnchor = nil
        NotificationCenter.default.post(name: .glassineDocumentDidReplacePDF,
                                        object: self,
                                        userInfo: info)
    }

    // MARK: Reloading

    private func startWatching() {
        guard !isClosed, let url = fileURL, watcher == nil else { return }
        watcher = FileWatcher(url: url) { [weak self] in
            guard let self else { return }
            switch self.kind {
            case .markdown: self.reloadFromDisk()
            case .pdf: self.reloadPDFFromDisk()
            }
        }
    }

    /// Another program rewrote the PDF (a LaTeX build, a script, another
    /// editor). Re-read it through NSDocument's revert, which keeps its own
    /// modification-date bookkeeping straight -- so the next highlight save does
    /// not complain that the file changed behind its back -- and clears the
    /// undo stack, whose entries point into the old pages. `revert` posts
    /// `glassineDocumentDidReplacePDF`, and the window keeps the reader's page
    /// (clamped if the new file is shorter) and re-runs any search.
    ///
    /// The file on disk wins. Highlights not yet written into it (the save
    /// waits 1.5 s) are dropped rather than saved over the new file, which
    /// would silently put the old pages back. The dropped ones are offered
    /// back as Markdown, so the reader can paste them somewhere safe.
    @MainActor
    private func reloadPDFFromDisk(onlyIfChanged: Bool = false) {
        guard !isClosed, kind == .pdf, let url = fileURL, let type = fileType else { return }
        // Our own save is landing; its completion re-baselines the watcher.
        guard !highlightSaveInProgress, pdfSavesInProgress == 0 else { return }
        do {
            // An unchanged rename must preserve unsaved highlights and undo.
            // Size and modification time survive moves between volumes, unlike
            // an inode, and comparing them never reads or hashes the PDF bytes.
            if onlyIfChanged, let current = PDFSourceSignature(url: url),
               current == pdfSourceSignature { return }
            // Excerpts are value snapshots; the old pages are gone after revert.
            let pending: [HighlightExcerpt] = isDocumentEdited ? savedHighlights.map(\.excerpt) : []
            try revert(toContentsOf: url, ofType: type)
            if !pending.isEmpty {
                // read(from:) cleared the page cache, so this is the new file.
                let surviving = Set(savedHighlights.map(\.excerpt))
                let lost = pending.filter { !surviving.contains($0) }
                if !lost.isEmpty {
                    let markdown = HighlightMarkdown.render(lost,
                        title: url.deletingPathExtension().lastPathComponent, sourceURL: url)
                    offerLostHighlights(markdown: markdown, count: lost.count)
                }
            }
        } catch {
            // Usually a file caught half-written; the writer's next event brings
            // another try. Until then the last good PDF stays on screen, and
            // a highlight save, seeing another revision, writes nothing.
            NSLog("Glassine: could not reload \(url.lastPathComponent): \(error)")
        }
    }

    /// Tests set this to observe what an outside rewrite dropped; nil in the app.
    var lostHighlightsHandler: ((_ markdown: String, _ count: Int) -> Void)?

    /// Tell the reader that highlights they had just made are not in the
    /// rewritten file, and let them copy them before they are gone.
    @MainActor
    private func offerLostHighlights(markdown: String, count: Int) {
        if let lostHighlightsHandler {
            lostHighlightsHandler(markdown, count)
            return
        }
        guard let window = windowControllers.first?.window else { return }
        let alert = NSAlert()
        alert.messageText = "“\(displayName ?? fileURL?.lastPathComponent ?? "This PDF")” was changed by another program."
        alert.informativeText = count == 1
            ? "A highlight or note you had just made was not yet saved and is not in the new version."
            : "\(count) highlights or notes you had just made were not yet saved and are not in the new version."
        alert.addButton(withTitle: "Copy as Markdown")
        alert.addButton(withTitle: "Discard")
        alert.beginSheetModal(for: window) { response in
            // No canCopyText gate: these are the reader's own highlights, and
            // only editable, unencrypted PDFs can have them.
            guard response == .alertFirstButtonReturn else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(markdown, forType: .string)
        }
    }

    /// Built on first reload rather than at init, so a PDF document never makes
    /// one, and always from the main actor.
    @MainActor
    private func makeReloader() -> MarkdownReloader {
        let made = MarkdownReloader()
        made.onContent = { [weak self] fresh in
            // Cached source can be newer than the PDF on screen after a
            // failure. A matching hash only rules out work if its last render
            // succeeded or is still running.
            guard let self, !self.isClosed,
                  self.content?.hash != fresh.hash || self.renderNeedsRetry else { return }
            self.content = fresh
            self.captureAnchor()
            self.startRender()
        }
        return made
    }

    @MainActor
    private func reloadFromDisk() {
        guard !isClosed, kind == .markdown, let url = fileURL else { return }
        if reloader == nil { reloader = makeReloader() }
        reloader?.reload(url: url)
    }

    /// Retire every reload still converting. The document is going away, or the
    /// file it points at has moved and what is in flight was read from the old
    /// path.
    @MainActor
    private func invalidateReloads() {
        reloader?.invalidate()
    }

    // Route the coordinated-write callback into the watcher instead of letting
    // NSDocument run its own revert machinery directly; the watcher's debounce and
    // signature gate then keep the two paths from rendering twice.
    override func presentedItemDidChange() {
        // Both kinds: a PDF rewritten through NSFileCoordinator (iCloud,
        // Finder) takes the same debounce and signature gate as one written
        // directly. Delivered on the presenter queue; `watcher` is owned by the
        // main actor (set in startWatching, cleared in close), so read it there.
        DispatchQueue.main.async { [weak self] in
            self?.watcher?.poke()
        }
    }

    override var fileURL: URL? {
        get { super.fileURL }
        set {
            let previous = super.fileURL
            super.fileURL = newValue
            guard previous != newValue else { return }
            // NSDocument uses this setter for Save As as well as moves. Keep
            // its thread-safe storage; only reader state belongs on main.
            if Thread.isMainThread {
                MainActor.assumeIsolated { fileURLChanged() }
            } else {
                DispatchQueue.main.async { [weak self] in self?.fileURLChanged() }
            }
        }
    }

    @MainActor
    private func fileURLChanged() {
        guard !isClosed, let watcher else { return }
        invalidateReloads()
        guard let url = fileURL else {
            watcher.stop()
            self.watcher = nil
            return
        }
        watcher.retarget(to: url)
        // Retargeting adopts the current signature and retires old callbacks.
        // Recover an unseen revision using the last-read or saved baseline, so
        // an unchanged move does not discard PDF edits. A pending highlight
        // save resolves fileURL when it runs and thus follows an unchanged move.
        // Let NSDocument finish updating its file bookkeeping before invoking
        // revert, which may itself set fileURL. A later URL change supersedes
        // this work, while retargeting above has already stopped old deliveries.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isClosed, self.fileURL == url else { return }
            switch self.kind {
            case .markdown: self.reloadFromDisk()
            case .pdf: self.reloadPDFFromDisk(onlyIfChanged: true)
            }
        }
    }

    override func close() {
        isClosed = true
        NotificationCenter.default.removeObserver(self, name: .glassinePrefsChanged, object: nil)
        observingPrefs = false
        // A render suspended at sleep may complete much later. A closed tab
        // must not install its result or present a delayed typesetting alert.
        renderGeneration += 1
        // close() is also NSDocument's explicit discard path after Don't Save.
        pendingHighlightSave?.cancel()
        pendingHighlightSave = nil
        watcher?.stop()
        watcher = nil
        MainActor.assumeIsolated { invalidateReloads() }
        super.close()
        if kind == .markdown { MarkdownRenderer.shared.releaseIfIdle() }
    }

    // MARK: Typography

    private func observePrefs() {
        guard !isClosed, !observingPrefs else { return }
        observingPrefs = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(prefsChanged), name: .glassinePrefsChanged, object: nil)
    }

    @objc private func prefsChanged() {
        guard !isClosed else { return }
        let current = MarkdownStyling.current
        guard kind == .markdown, current != styling else { return }
        styling = current
        // The Markdown itself has not changed, only the stylesheet wrapped
        // around it, so the cached body is reused as is -- but every page break
        // moves, so where the reader is has to be remembered by heading.
        MainActor.assumeIsolated { captureAnchor() }
        startRender()
    }

    // MARK: Export

    override func data(ofType typeName: String) throws -> Data {
        guard canEditHighlights, typeName == UTType.pdf.identifier, let pdf else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError,
                          userInfo: [NSLocalizedDescriptionKey: hasSignatureFields
                            ? "PDFs with signature fields are read-only to protect their signatures."
                            : "This document cannot be saved as an editable PDF."])
        }
        let endProgress = showPDFSaveProgress()
        defer { endProgress() }
        // PDFKit rewrites the whole PDF and can regenerate third-party markup
        // appearances. It does not preserve incremental history or linearization.
        guard let data = ReaderPage.withOriginalBounds({ pdf.dataRepresentation() }) else {
            throw Self.nothingToExport
        }
        return data
    }

    private func showPDFSaveProgress() -> () -> Void {
        guard pdfSourceByteCount >= 32 * 1024 * 1024 else { return {} }
        let accessories = windowControllers.compactMap { controller -> (NSWindow, NSTitlebarAccessoryViewController)? in
            guard let window = controller.window else { return nil }
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.usesThreadedAnimation = true
            spinner.startAnimation(nil)
            let label = NSTextField(labelWithString: "Saving PDF…")
            label.font = .systemFont(ofSize: 12)
            let stack = NSStackView(views: [spinner, label])
            stack.spacing = 8
            stack.frame = NSRect(x: 0, y: 0, width: 140, height: 24)
            let accessory = NSTitlebarAccessoryViewController()
            accessory.layoutAttribute = .right
            accessory.view = stack
            window.addTitlebarAccessoryViewController(accessory)
            window.displayIfNeeded()
            return (window, accessory)
        }
        return {
            for (window, accessory) in accessories {
                if let index = window.titlebarAccessoryViewControllers.firstIndex(of: accessory) {
                    window.removeTitlebarAccessoryViewController(at: index)
                }
            }
        }
    }

    @objc func exportHighlightsAsMarkdown(_ sender: Any?) {
        guard kind == .pdf, !savedHighlights.isEmpty, canCopyText,
              let window = windowControllers.first?.window else { return }
        // Snapshot before the panel opens, so an external revert or later edit
        // cannot mix page identities in an export already underway.
        let markdown = highlightsMarkdown()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [Self.markdownType]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "Document") + " — Highlights.md"
        panel.directoryURL = fileURL?.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do { try markdown.write(to: url, atomically: true, encoding: .utf8) }
            catch { self?.presentError(error) }
        }
    }

    @objc func exportAsPDF(_ sender: Any?) {
        guard let window = windowControllers.first?.window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        let base = fileURL?.deletingPathExtension().lastPathComponent
            ?? (displayName ?? "Document")
        panel.nameFieldStringValue = base + ".pdf"
        if let directory = fileURL?.deletingLastPathComponent() {
            panel.directoryURL = directory
        }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, let destination = panel.url else { return }
            self.pdfDataForExport { result in
                switch result {
                case .success(let data):
                    do { try data.write(to: destination, options: .atomic) } catch { self.presentError(error) }
                case .failure(let error):
                    self.presentError(error)
                }
            }
        }
    }

    /// True when what is on screen is not what should leave the app: a
    /// continuous Markdown render is one 40-inch page, which is a way to read
    /// and not a thing to hand someone or feed a printer.
    /// Use the installed layout: the Pages preference can change before its
    /// asynchronous render has replaced the continuous PDF.
    var needsPaginatedOutput: Bool { kind == .markdown && isContinuousMarkdown }

    /// The document an export or a print should use. Output is always
    /// paginated, so a continuous render is typeset a second time under its own
    /// renderer key, one per `purpose` -- the document's own render is not
    /// superseded, and a print does not cancel a waiting export -- and given
    /// the same outline. Anything else is what is already on screen.
    func paginatedDocumentForOutput(
        purpose: String = "export",
        _ completion: @escaping (Swift.Result<PDFDocument, Error>) -> Void
    ) {
        guard needsPaginatedOutput, let bodyHTML = content?.html else {
            guard let pdf else {
                completion(.failure(Self.nothingToExport))
                return
            }
            completion(.success(pdf))
            return
        }
        let html = MarkdownHTML.page(body: bodyHTML,
                                     title: displayName ?? "",
                                     styling: styling.paginated)
        let outline = content?.headings ?? []
        let typesetter = markdownTypesetter ?? MarkdownRenderer.shared
        typesetter.render(html: html, baseURL: fileURL, key: renderKey + "." + purpose,
                          layout: .pages) { result in
            switch result {
            case .success(let rendered):
                MarkdownDocumentModel.applyOutline(outline, to: rendered.document)
                completion(.success(rendered.document))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func pdfDataForExport(_ completion: @escaping (Swift.Result<Data, Error>) -> Void) {
        // Deliberately not the raw render bytes for Markdown: those still carry
        // the glassine-outline:// link annotations and none of the bookmarks.
        // Copying the original bytes keeps a PDF export byte-identical;
        // dataRepresentation() re-serialises and is only the fallback.
        // Export never re-reads the path: a rewrite Glassine has not yet
        // reloaded (or a half-written file) would otherwise be exported in
        // place of what is on screen.
        if kind == .pdf, !isDocumentEdited, let bytes = pdfSourceBytes {
            completion(.success(bytes))
            return
        }
        paginatedDocumentForOutput { result in
            switch result {
            case .success(let document):
                guard let data = ReaderPage.withOriginalBounds({ document.dataRepresentation() }) else {
                    completion(.failure(Self.nothingToExport))
                    return
                }
                completion(.success(data))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    /// Cheap enough for menu validation; preparing a print copy happens only
    /// after the user invokes Print. Markdown waits for its first render.
    var canPrint: Bool {
        guard let pdf else { return false }
        return !pdf.isLocked && pdf.allowsPrinting && pdf.pageCount > 0
    }

    /// The PDF's own copy permission, for paths that write extracted text themselves.
    var canCopyText: Bool {
        guard let pdf else { return false }
        return !pdf.isLocked && pdf.allowsCopying
    }

    /// A detached print source keeps transient display bounds and find ink out
    /// of PDFKit's print workers. Copying also retains the current unlocked
    /// permission state; reopening serialized encrypted bytes would relock it.
    func documentForPrinting() -> PDFDocument? {
        guard canPrint, let pdf,
              let snapshot = ReaderPage.withOriginalBounds({ pdf.copy() as? PDFDocument }),
              !snapshot.isLocked, snapshot.allowsPrinting else { return nil }
        return snapshot
    }

    private static let nothingToExport = NSError(
        domain: NSCocoaErrorDomain,
        code: NSFileWriteUnknownError,
        userInfo: [NSLocalizedDescriptionKey: "There is nothing to export yet."])

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(exportAsPDF(_:)) { return pdf != nil }
        if item.action == #selector(exportHighlightsAsMarkdown(_:)) { return hasHighlights && canCopyText }
        if item.action == #selector(removeAuthorNames(_:)) { return canEditHighlights && hasAuthorNames }
        if item.action == #selector(save(_:)) || item.action == #selector(saveAs(_:)) {
            return canEditHighlights
        }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: PDFDocumentDelegate

    func classForPage() -> AnyClass {
        // Normally done at launch already; this covers a document opened
        // without the app delegate (the tests). Idempotent and cheap.
        ScanSelectionPatch.install()
        return ReaderPage.self
    }

    func didMatchString(_ instance: PDFSelection) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { findSink?.findDidMatch(instance) }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.findSink?.findDidMatch(instance) }
            }
        }
    }

    /// PDFKit names the document the search ran in, which is what lets the find
    /// controller tell its own search's end from a straggler belonging to a
    /// document a Markdown reload has already replaced.
    func documentDidEndDocumentFind(_ notification: Notification) {
        let source = notification.object as? PDFDocument
        if Thread.isMainThread {
            MainActor.assumeIsolated { deliverFindEnd(from: source) }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.deliverFindEnd(from: source) }
            }
        }
    }

    @MainActor
    private func deliverFindEnd(from source: PDFDocument?) {
        guard let sink = findSink else { return }
        if let source {
            sink.findDidEnd(in: source)
        } else {
            sink.findDidEnd()
        }
    }
}
