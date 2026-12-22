import AppKit
import GlassineCore
import PDFKit

extension NSToolbarItem.Identifier {
    static let pageIndicator = NSToolbarItem.Identifier("glassine.pageIndicator")
    static let search = NSToolbarItem.Identifier("glassine.search")
    static let searchCount = NSToolbarItem.Identifier("glassine.searchCount")
    static let searchNav = NSToolbarItem.Identifier("glassine.searchNav")
}

/// Toolbar view for the page indicator: just a container that shows a
/// pointing-hand cursor, so the number reads as clickable.
private final class PageIndicatorContainer: NSView {
    /// While the page field is being edited the capsule gets an accent ring:
    /// the tinted field alone reads as "the number got selected" in dark mode,
    /// not as a box you are typing in.
    var isEditing = false {
        didSet { applyEditingBorder() }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyEditingBorder()
    }

    func applyEditingBorder() {
        wantsLayer = true
        guard let layer else { return }
        layer.cornerRadius = 6   // matches the toolbar item's capsule
        layer.borderWidth = isEditing ? 1.5 : 0
        guard isEditing else {
            layer.borderColor = nil
            return
        }
        // A CGColor is resolved once and does not follow the appearance, so
        // pin it to ours every time the ring goes up.
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.borderColor = NSColor.controlAccentColor.cgColor
        }
    }
}

/// One window (or tab) per document: sidebar + PDFView, a unified toolbar with
/// a page indicator and a search field, incremental find, and reading-position
/// memory.
final class ReaderWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate,
                                    NSSearchFieldDelegate, NSTextFieldDelegate,
                                    NSMenuItemValidation, FindControllerDelegate {

    private let glassineDocument: GlassineDocument
    private let readerVC: ReaderViewController
    private let sidebarVC: SidebarViewController
    private let splitVC = NSSplitViewController()
    private var sidebarItem: NSSplitViewItem?
    private var didSettleSidebar = false
    private lazy var readerMode = ReaderModeController(document: glassineDocument, pdfView: pdfView)
    private var readerModeSettingsController: ReaderModeSettingsController?
    private var isInstallingDocument = false

    private let pageLabel = NSTextField(labelWithString: "")
    private let pageField = NSTextField()
    private weak var pageIndicator: PageIndicatorContainer?
    private weak var pageIndicatorItem: NSToolbarItem?
    private weak var searchItem: NSSearchToolbarItem?
    private let searchCountLabel = NSTextField(labelWithString: "")

    /// The find state machine, in Core. This controller is its delegate and
    /// keeps the label, the counter and the prev/next control.
    private let findController = FindController()
    private var searchNavControl: NSSegmentedControl?
    /// The find controller's last `canStep`, re-applied when the nav control is
    /// re-inserted for a new search.
    private var searchCanStep = false
    /// Reading-position memory, in Core: the saved position (read once, at
    /// init), the restore gate, the two-pass jump and the install target.
    private let position: ReadingPosition
    /// The page indicator's fixed width, which has to grow or shrink when a
    /// Markdown re-render changes the page count.
    private var pageIndicatorWidth: NSLayoutConstraint?
    /// The clip view the progress readout watches. PDFKit builds a fresh
    /// document view for every document, so this is re-resolved after each
    /// install rather than looked up once.
    private weak var progressClipView: NSClipView?
    /// One debounce for everything that follows the scroll: the progress
    /// readout and the outline selection.
    private var scrollRefreshPending = false
    /// Go to Page's label index, built the first time the field is used rather
    /// than at open, and kept while the same PDFDocument is installed: a
    /// reload or a re-render installs a new one, which the identity check sees.
    private var pageJump: PageJump?
    private weak var pageJumpDocument: PDFDocument?
    /// Whether the installed PDFDocument's catalog has labels that can differ
    /// from the page numbers, so the indicator asks the current page for its
    /// label. Decided from the catalog alone, once per document.
    private var labelsMayDiffer = false
    private weak var labelsMayDifferDocument: PDFDocument?
    /// What Go to Page opened with, and on which page: committed unchanged,
    /// it stays there, even when the number it holds is some other page's
    /// label.
    private var pageFieldOpening: (text: String, index: Int)?

    private var pdfView: ReaderPDFView { readerVC.pdfView }
    private var pageCount: Int { glassineDocument.pdf?.pageCount ?? 0 }

    // MARK: Init

    /// The tab group every reader window belongs to, and how the app tells a
    /// reader window apart from the Recents window in `NSApp.windows`.
    static let tabbingIdentifier = NSWindow.TabbingIdentifier("GlassineReader")

    /// Is a document on screen? A minimised window counts; a closed one, which
    /// AppKit keeps around because reader windows are not released on close,
    /// does not.
    static var anyWindowIsOpen: Bool {
        NSApp.windows.contains {
            $0.tabbingIdentifier == tabbingIdentifier && ($0.isVisible || $0.isMiniaturized)
        }
    }

    init(document: GlassineDocument) {
        glassineDocument = document
        let reader = ReaderViewController(document: document)
        readerVC = reader
        sidebarVC = SidebarViewController(pdfView: reader.pdfView,
                                          isContinuousMarkdown: document.isContinuousMarkdown)
        sidebarVC.highlights.document = document
        position = ReadingPosition(
            pdfView: reader.pdfView,
            saved: document.fileURL.flatMap { Prefs.lastPosition(for: $0) },
            url: { [weak document] in document?.fileURL })

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 1040),
            // The chrome host keeps the PDF below contentLayoutGuide, so only
            // the shared chrome backing extends beneath the toolbar and tabs.
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.tabbingMode = .preferred
        window.tabbingIdentifier = Self.tabbingIdentifier
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.contentMinSize = Self.minimumContentSize

        super.init(window: window)

        window.delegate = self
        shouldCascadeWindows = false

        findController.document = document.pdf
        findController.delegate = self
        document.findSink = findController
        reader.onInversionChanged = { [weak self] inverted in
            self?.applyInversion(inverted)
        }

        buildContent()
        readerMode.preservePosition = { [weak self] changes in
            guard let self, let pdf = self.pdfView.document else { changes(); return }
            // The replacement path already owns the target and its queued
            // restore. Synchronous custom trimming joins that same install.
            guard !self.isInstallingDocument else { changes(); return }
            let target = self.position.targetForInstall(initial: !self.position.restoreStarted)
            self.position.beginInstall()
            changes()
            self.position.aim(in: pdf, target: target) { [weak self, weak pdf] in
                guard let self, self.pdfView.document === pdf else { return }
                // Same document, new geometry: the matches are still valid, so
                // they are re-applied rather than searched for again (which
                // would also drop the reader's text selection).
                self.finishInstall(rerunFind: false)
            }
        }
        // A long document trims the reader's own pages first. At open that is
        // the saved position, which PDFView has not scrolled to yet.
        readerMode.readingPageIndex = { [weak self] in
            guard let self else { return nil }
            return self.position.targetForInstall(initial: !self.position.restoreStarted)?.pageIndex
        }
        readerMode.onPreparationChanged = { [weak reader] in reader?.setReaderModePreparing($0) }
        reader.onViewportSizeChange = { [weak self] in self?.readerMode.viewportDidChange() }
        reader.pdfView.onReaderModeZoomToFit = { [weak self] in self?.readerMode.zoomToFit() }
        reader.pdfView.onReaderModeManualZoom = { [weak self] in self?.readerMode.manualZoomChosen() }
        sidebarVC.onSearchRequested = { [weak self] in self?.focusSidebarSearch(nil) }
        sidebarVC.searchResults.queryField.delegate = self
        sidebarVC.searchResults.queryField.target = self
        sidebarVC.searchResults.queryField.action = #selector(searchChanged(_:))
        sidebarVC.searchResults.onSelect = { [weak self] index in
            self?.findController.showMatch(index)
        }
        sidebarVC.highlights.onSelect = { [weak self] highlight in
            guard let self, highlight.page.document === self.pdfView.document else { return }
            self.pdfView.setCurrentSelection(nil, animate: false)
            self.pdfView.go(to: highlight.annotation.bounds.insetBy(dx: -16, dy: -24), on: highlight.page)
        }
        reader.pdfView.onEditHighlightNote = { [weak self] annotation in
            self?.sidebarVC.highlights.editNote(for: annotation)
        }
        reader.pdfView.onHighlightsAdded = { [weak self] annotations in
            guard let self else { return }
            self.sidebarVC.highlights.refresh(select: annotations.first)
            if let document = self.document as? GlassineDocument, let window = self.window {
                AuthorPrompt.shared.highlightsAdded(annotations, in: document, window: window)
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(highlightsChanged(_:)),
            name: .glassineHighlightsDidChange, object: document)
        NotificationCenter.default.addObserver(self, selector: #selector(documentDidUnlock(_:)),
            name: .PDFDocumentDidUnlock, object: nil)
        // Installing the content view controller resizes the window to the
        // split view's fitting size (320pt wide, no height), so the frame is
        // chosen only after it: the autosaved one if there is one, else the
        // default clamped to the screen.
        sizeWindowInitially(window)
        buildToolbar()
        configurePageControls()
        applyWindowAppearance()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(prefsChanged),
            name: .glassinePrefsChanged,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(pageChanged),
            name: .PDFViewPageChanged,
            object: pdfView
        )
        // Zooming changes how much of a continuous document fits on screen, and
        // with it the fraction the reader has behind them.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollGeometryChanged),
            name: .PDFViewScaleChanged,
            object: pdfView
        )
        NotificationCenter.default.addObserver(self, selector: #selector(readerScaleChanged),
                                               name: .PDFViewScaleChanged, object: pdfView)
        // Markdown documents get their PDF asynchronously, and again on every
        // reload; this is the one place a new document is installed.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(documentDidReplacePDF(_:)),
            name: .glassineDocumentDidReplacePDF,
            object: document
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// Keep the sidebar and the find highlights in step with the page inversion.
    private func applyInversion(_ inverted: Bool) {
        sidebarVC.setContentFilters(inverted ? ReaderViewController.makeDarkFilters() : [])
        applyHighlights()
        applyWindowAppearance()
    }

    @objc private func prefsChanged() {
        applyWindowAppearance()
    }

    private func applyWindowAppearance() {
        guard let window else { return }
        WindowChrome.apply(to: window)
    }

    /// Dark mode recolours the matched glyphs green in ReaderPage; light mode
    /// uses PDFKit's own translucent highlight.
    private func applyHighlights() {
        let inverted = readerVC.isInverted
        let allMatches = findController.matches
        let limited = allMatches.count > SearchResultsViewController.liveHighlightLimit
        let matches = limited ? [allMatches[findController.matchIndex]] : allMatches
        let current = limited ? 0 : findController.matchIndex
        pdfView.isInverted = inverted
        if inverted {
            // The reverse-video boxes are the highlight; suppress PDFKit's own
            // translucent selection wash so it does not double up on them.
            for selection in matches { selection.color = .clear }
            pdfView.highlightedSelections = nil
            pdfView.setFindMatches(matches, current: current)
        } else {
            pdfView.setFindMatches([], current: 0)
            for selection in matches {
                selection.color = NSColor.systemGreen.withAlphaComponent(0.35)
            }
            pdfView.highlightedSelections = matches.isEmpty ? nil : matches
        }
    }

    private static let defaultContentSize = NSSize(width: 960, height: 1040)
    private static let minimumContentSize = NSSize(width: 480, height: 360)

    /// The autosave string is "x y w h sx sy sw sh" in points.
    private static func hasUsableSavedFrame(named name: String) -> Bool {
        guard let raw = UserDefaults.standard.string(forKey: "NSWindow Frame \(name)") else {
            return false
        }
        let parts = raw.split(separator: " ").compactMap { Double($0) }
        guard parts.count >= 4 else { return false }
        return parts[2] >= minimumContentSize.width && parts[3] >= minimumContentSize.height
    }

    /// First-launch screen: the widest landscape display (Dan reads on the
    /// landscape Studio Display, not the portrait one), else whatever there is.
    private static var preferredScreen: NSScreen? {
        let landscape = NSScreen.screens.filter { $0.frame.width > $0.frame.height }
        return landscape.max { $0.frame.width < $1.frame.width } ?? NSScreen.main
    }

    /// The default frame: defaultContentSize clamped to fit, centred on the
    /// preferred screen.
    private static func defaultFrame(for window: NSWindow) -> NSRect {
        var size = defaultContentSize
        let chrome = window.frame.height - window.contentLayoutRect.height
        guard let screen = preferredScreen else {
            return NSRect(origin: .zero, size: NSSize(width: size.width, height: size.height + chrome))
        }
        let visible = screen.visibleFrame
        size.width = min(size.width, visible.width)
        size.height = min(size.height, visible.height - chrome)
        let frameSize = NSSize(width: size.width, height: size.height + chrome)
        return NSRect(
            x: visible.midX - frameSize.width / 2,
            y: visible.midY - frameSize.height / 2,
            width: frameSize.width,
            height: frameSize.height
        )
    }

    private func sizeWindowInitially(_ window: NSWindow) {
        if !Self.hasUsableSavedFrame(named: "ReaderWindow") {
            // A build that predates this sizing logic autosaved the collapsed
            // 320x32 frame, and setFrameAutosaveName below would restore it
            // (clamped up to contentMinSize), so drop it first.
            UserDefaults.standard.removeObject(forKey: "NSWindow Frame ReaderWindow")
            window.setFrame(Self.defaultFrame(for: window), display: false)
        }
        // Restores the saved frame when there is one, and saves from here on.
        window.setFrameAutosaveName("ReaderWindow")
    }

    private func buildContent() {
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        sidebarItem.minimumThickness = 240
        sidebarItem.maximumThickness = 360
        sidebarItem.canCollapse = true
        sidebarItem.isCollapsed = true
        sidebarItem.allowsFullHeightLayout = true

        let contentItem = NSSplitViewItem(viewController: readerVC)
        contentItem.minimumThickness = 320

        splitVC.addSplitViewItem(sidebarItem)
        splitVC.addSplitViewItem(contentItem)
        self.sidebarItem = sidebarItem

        // Installing this shrinks the window to the split view's fitting
        // size (320pt wide, no height); sizeWindowInitially runs afterwards.
        // Deliberately no preferredContentSize: the window keeps snapping
        // back to it, which broke user resizing and window tiling.
        guard let window else { return }
        WindowChromeContentController.install(in: window, body: splitVC)
    }

    private func buildToolbar() {
        // Toolbars sharing an identifier are kept in sync by AppKit, so
        // removing the page indicator for one continuous Markdown window would
        // strip it from every other window (and every window opened after).
        let toolbar = NSToolbar(identifier: "GlassineReaderToolbar.\(UUID().uuidString)")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window?.toolbar = toolbar
    }

    // MARK: Page indicator

    private var indicatorFont: NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    }

    private func configurePageControls() {
        let font = indicatorFont

        // Idle state: one label holding the whole "Page 13 of 30" string, so it is
        // centred in the capsule by construction whatever the digit count.
        pageLabel.alignment = .center
        pageLabel.font = font
        pageLabel.toolTip = indicatorToolTip
        pageLabel.translatesAutoresizingMaskIntoConstraints = false

        // Editing state: an unbezelled field in the same place. The toolbar
        // item's capsule is the only chrome; the accent tint is the caret hint.
        pageField.isEditable = true
        pageField.isSelectable = true
        pageField.isBezeled = false
        pageField.isBordered = false
        pageField.drawsBackground = false
        pageField.focusRingType = .none
        pageField.alignment = .center
        pageField.font = font
        pageField.textColor = .labelColor
        pageField.delegate = self
        pageField.target = self
        pageField.action = #selector(commitPageField)
        pageField.wantsLayer = true
        pageField.layer?.cornerRadius = 4
        pageField.layer?.masksToBounds = true
        pageField.isHidden = true
        // Editing is only ever entered deliberately (a click or ⌥⌘G); this
        // keeps the key-view loop from handing it focus on its own.
        pageField.refusesFirstResponder = true
        pageField.translatesAutoresizingMaskIntoConstraints = false

        updatePageField()
    }

    private func makePageIndicatorItem() -> NSToolbarItem {
        let container = PageIndicatorContainer()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(pageLabel)
        container.addSubview(pageField)
        pageIndicator = container

        // Fixed width, sized for the widest string this document can show, so
        // the capsule never resizes while paging; the label centres inside it.
        let width = container.widthAnchor.constraint(equalToConstant: currentIndicatorWidth)
        pageIndicatorWidth = width

        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 22),
            width,

            pageLabel.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            pageLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),

            pageField.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
            pageField.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -6),
            pageField.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])

        let click = NSClickGestureRecognizer(target: self, action: #selector(beginPageEdit))
        container.addGestureRecognizer(click)

        let item = NSToolbarItem(itemIdentifier: .pageIndicator)
        item.label = "Page"
        item.paletteLabel = "Page"
        item.toolTip = indicatorToolTip
        item.view = container
        item.isBordered = true
        item.visibilityPriority = .high
        pageIndicatorItem = item
        return item
    }

    /// True while the reader is showing a continuous Markdown render: one very
    /// tall page, where "1 of 1" says nothing and a percentage says everything.
    private var showsProgress: Bool { glassineDocument.isContinuousMarkdown }

    /// A labelled document's capsule also holds "XXVIII (N of N)"; a longer
    /// label is shortened to fit rather than widening it, so the width is
    /// fixed at open without reading a single label.
    private func indicatorWidth(for pageCount: Int, labelled: Bool) -> CGFloat {
        let widest = PageReadout.sizingSamples(pageCount: pageCount, labelled: labelled)
            .map(measureIndicatorText).max() ?? 0
        return ceil(widest) + 20
    }

    private func measureIndicatorText(_ text: String) -> CGFloat {
        text.size(withAttributes: [.font: indicatorFont]).width
    }

    /// Sized for "100%", so the capsule does not jitter as the reader scrolls.
    private var progressIndicatorWidth: CGFloat {
        ceil("100%".size(withAttributes: [.font: indicatorFont]).width) + 20
    }

    private var currentIndicatorWidth: CGFloat {
        if showsProgress { return progressIndicatorWidth }
        let labelled = pdfView.document.map(pageLabelsMayDiffer(in:)) ?? false
        return indicatorWidth(for: pageCount, labelled: labelled)
    }

    private var indicatorToolTip: String {
        showsProgress ? "Go to position (\u{2325}\u{2318}G)" : "Go to page (\u{2325}\u{2318}G)"
    }

    /// Width and tooltip both depend on which readout the capsule is showing,
    /// so they are re-applied together whenever the layout can have changed.
    private func updateIndicatorMode() {
        pageIndicatorWidth?.constant = currentIndicatorWidth
        pageLabel.toolTip = indicatorToolTip
        pageIndicatorItem?.toolTip = indicatorToolTip
    }

    private var currentPageNumber: Int? {
        guard let pdf = pdfView.document, let page = pdfView.currentPage else { return nil }
        let index = pdf.index(for: page)
        return index == NSNotFound ? nil : index + 1
    }

    private func updatePageField() {
        if showsProgress {
            updateProgressLabel()
            return
        }
        guard let pdf = pdfView.document, let page = pdfView.currentPage,
              let number = currentPageNumber, pageCount > 0 else {
            pageLabel.stringValue = ""
            pageLabel.toolTip = indicatorToolTip
            return
        }
        // Only this page's label, and only when the catalog has some that can
        // differ from the numbers: the page is already built, so it is cheap.
        let label = pageLabelsMayDiffer(in: pdf) ? page.label : nil
        let text = PageReadout.text(index: number - 1, pageCount: pageCount, label: label)
        var value = text.value
        if text.isLabelled {
            // The capsule is sized for a label of about six capitals; a longer
            // one gives way in the middle, and the tooltip keeps it whole.
            let room = currentIndicatorWidth - 20 - measureIndicatorText(text.trailing)
            value = PageReadout.fitted(text.value, within: Double(room)) {
                Double(self.measureIndicatorText($0))
            }
        }
        indicate(prefix: text.prefix, value: value, trailing: text.trailing)
        pageLabel.toolTip = value == text.value
            ? indicatorToolTip : "\(text.string)\n\(indicatorToolTip)"
        if pageField.isHidden { pageField.stringValue = "\(number)" }
    }

    private func updateProgressLabel() {
        let percent = currentProgressPercent
        indicate(value: "\(percent)", trailing: "%")
        if pageField.isHidden { pageField.stringValue = "\(percent)" }
    }

    /// The readout is one attributed string so the capsule centres it whatever
    /// its width: the number or label in label colour, the rest a shade back.
    private func indicate(prefix: String = "", value: String, trailing: String) {
        let font = indicatorFont
        let text = NSMutableAttributedString(
            string: prefix,
            attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
        text.append(NSAttributedString(
            string: value,
            attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
        text.append(NSAttributedString(
            string: trailing,
            attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
        pageLabel.attributedStringValue = text
    }

    // MARK: Reading progress (continuous Markdown)

    /// The scroll geometry behind the progress readout: the clip view that
    /// frames the visible area, and the document view it slides over.
    private var scrollGeometry: (clip: NSClipView, documentView: NSView)? {
        guard let documentView = pdfView.documentView,
              let clip = documentView.enclosingScrollView?.contentView
        else { return nil }
        return (clip, documentView)
    }

    /// How far through the scrollable range the top of the visible area sits:
    /// 0 at the top of the document, 1 once its bottom edge is at the bottom of
    /// the view. A page shorter than the view is entirely on screen, so it is
    /// read: 100%.
    private var readingProgress: CGFloat {
        guard let (clip, documentView) = scrollGeometry else { return 0 }
        let span = documentView.bounds.height - clip.bounds.height
        // PDFKit's document view is flipped, but the geometry is cheap to state
        // for both so a future PDFKit cannot invert the readout silently.
        let travelled = documentView.isFlipped
            ? clip.bounds.minY - documentView.bounds.minY
            : documentView.bounds.maxY - clip.bounds.maxY
        return ReadingProgress.fraction(travelled: travelled, span: span)
    }

    private var currentProgressPercent: Int {
        Int((readingProgress * 100).rounded())
    }

    /// Put the top of the visible area at `fraction` of the scrollable range.
    private func scrollToProgress(_ fraction: CGFloat) {
        guard let (clip, documentView) = scrollGeometry else { return }
        let span = documentView.bounds.height - clip.bounds.height
        guard let travelled = ReadingProgress.offset(forFraction: fraction, span: span) else {
            return
        }
        var origin = clip.bounds.origin
        origin.y = documentView.isFlipped
            ? documentView.bounds.minY + travelled
            : documentView.bounds.maxY - clip.bounds.height - travelled
        clip.scroll(to: origin)
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
        updatePageField()
    }

    /// A continuous document scrolls without ever changing page, so
    /// .PDFViewPageChanged never fires and the clip view's own bounds
    /// notification is the only thing that reports movement. Watched for every
    /// document, not only a continuous one: scrolling within an ordinary PDF
    /// page moves between headings too, and the outline has to follow.
    /// Re-resolved after every install: PDFKit builds a new document view for
    /// each document.
    private func observeScrollGeometry() {
        let clip = pdfView.documentView?.enclosingScrollView?.contentView
        guard clip !== progressClipView else { return }
        if let previous = progressClipView {
            NotificationCenter.default.removeObserver(
                self, name: NSView.boundsDidChangeNotification, object: previous)
        }
        progressClipView = clip
        guard let clip else { return }
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollGeometryChanged),
            name: NSView.boundsDidChangeNotification,
            object: clip
        )
    }

    /// Coalesced: a scroll posts this every frame, and relaying the label out
    /// each time is wasted work when the percentage barely moves.
    ///
    /// The outline follows the *scroll*, not just the page: a continuous
    /// Markdown document never changes page at all, and even in a paginated one
    /// several headings can share a page, so `.PDFViewPageChanged` alone leaves
    /// the sidebar selection stuck behind the reader. `syncSelection` never
    /// navigates -- its own `isSyncingSelection` guard keeps the outline view's
    /// selection handler from turning round and scrolling the reader back.
    @objc private func scrollGeometryChanged() {
        guard !scrollRefreshPending else { return }
        scrollRefreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            self.scrollRefreshPending = false
            if self.showsProgress { self.updateProgressLabel() }
            self.sidebarVC.syncSelection()
            self.savePositionAfterScroll()
        }
    }

    /// The longest a scroll goes unsaved. A page change saves at once, but a
    /// continuous Markdown document never changes page, so without this its
    /// place was written only when the window closed, and a crash, force quit
    /// or power loss lost it. A variable so tests can shorten it.
    var positionSaveInterval: TimeInterval = 1
    private var positionSavePending = false

    /// At most one write per interval, taken at its end, so the last place a
    /// scroll stopped is what is kept. `position.save` itself does nothing
    /// until a restore has finished, or once the window has closed.
    private func savePositionAfterScroll() {
        guard !positionSavePending else { return }
        positionSavePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + positionSaveInterval) { [weak self] in
            guard let self else { return }
            self.positionSavePending = false
            self.position.save()
        }
    }

    /// Save where the reader is now, for the app quitting.
    func saveReadingPosition() {
        position.saveOnClose()
    }

    /// Swap the label for the editable field, with the number (or the label
    /// the indicator showed) preselected.
    @objc func beginPageEdit() {
        guard pageCount > 0, pageField.isHidden else { return }
        if showsProgress {
            pageField.stringValue = "\(currentProgressPercent)"
            pageField.placeholderString = "0\u{2013}100"
            pageFieldOpening = nil
        } else {
            let prefill = pageFieldPrefill ?? ""
            pageField.stringValue = prefill
            pageFieldOpening = currentPageNumber.map { (prefill, $0 - 1) }
            // Emptying the field should still say what a legal answer looks like,
            // and in a book numbered i, ii … A-1 that includes its own labels,
            // which come first: a label "1" is found before physical page 1.
            let range = "1\u{2013}\(pageCount)"
            let labelled = pdfView.document.map { pageJump(for: $0).hasLabels } ?? false
            pageField.placeholderString = labelled ? "label or \(range)" : range
        }
        pageLabel.isHidden = true
        pageField.isHidden = false
        pageField.refusesFirstResponder = false
        pageIndicator?.isEditing = true
        window?.makeFirstResponder(pageField)
        pageField.currentEditor()?.selectAll(nil)
    }

    /// Back to the idle label. Never navigates on its own.
    private func endPageEdit() {
        guard !pageField.isHidden else { return }
        pageField.isHidden = true
        pageField.drawsBackground = false
        pageField.refusesFirstResponder = true
        pageIndicator?.isEditing = false
        pageLabel.isHidden = false
        updatePageField()
    }

    @objc private func commitPageField() {
        defer {
            endPageEdit()
            window?.makeFirstResponder(pdfView)
        }
        guard let pdf = pdfView.document, pdf.pageCount > 0 else { return }
        let text = pageField.stringValue.trimmingCharacters(in: .whitespaces)
        if showsProgress {
            guard let requested = Int(text) else { return }
            scrollToProgress(CGFloat(min(max(requested, 0), 100)) / 100)
            return
        }
        guard let target = pageCommitTarget(for: text, in: pdf) else { return }
        let current = pdfView.currentPage.map { pdf.index(for: $0) } ?? NSNotFound
        if target != current, let page = pdf.page(at: target) {
            pdfView.go(to: page)
        }
    }

    /// The zero-based page Go to Page's `text` names: one of the document's
    /// page labels, or a page number. A whole number past either end that no
    /// page is labelled with still clamps to the first or last page, as it
    /// did before labels were accepted.
    func pageTarget(for text: String, in pdf: PDFDocument) -> Int? {
        pageJump(for: pdf).resolve(text) ?? Int(text).map({ min(max($0, 1), pdf.pageCount) - 1 })
    }

    /// Where committing `text` goes: nowhere new when it is what the field
    /// opened with on this page. The physical number offered on a page whose
    /// label repeats an earlier one can itself be another page's label, and
    /// an Enter that changed nothing should not jump there.
    func pageCommitTarget(for text: String, in pdf: PDFDocument) -> Int? {
        let current = pdfView.currentPage.map { pdf.index(for: $0) }
        if let opening = pageFieldOpening, opening.text == text, opening.index == current {
            return current
        }
        return pageTarget(for: text, in: pdf)
    }

    /// What the field opens with: the label the indicator shows, unshortened,
    /// when committing it unchanged lands back on this page; else the number.
    var pageFieldPrefill: String? {
        guard let pdf = pdfView.document, let page = pdfView.currentPage else { return nil }
        let index = pdf.index(for: page)
        guard index != NSNotFound else { return nil }
        guard pageLabelsMayDiffer(in: pdf) else { return String(index + 1) }
        return PageReadout.prefill(index: index, label: page.label, jump: pageJump(for: pdf))
    }

    /// The idle readout and its tooltip as shown. For tests.
    var pageIndicatorReadout: (text: String, toolTip: String?) {
        (pageLabel.stringValue, pageLabel.toolTip)
    }

    /// The capsule's fixed width for the installed document. For tests.
    var pageIndicatorWidthForCurrentDocument: CGFloat { currentIndicatorWidth }

    private func pageJump(for pdf: PDFDocument) -> PageJump {
        if let pageJump, pageJumpDocument === pdf { return pageJump }
        let jump = PageJump(labels: Self.pageLabels(of: pdf))
        pageJump = jump
        pageJumpDocument = pdf
        return jump
    }

    private func pageLabelsMayDiffer(in pdf: PDFDocument) -> Bool {
        if labelsMayDifferDocument === pdf { return labelsMayDiffer }
        labelsMayDiffer = Self.pageLabelsMayDiffer(in: pdf)
        labelsMayDifferDocument = pdf
        return labelsMayDiffer
    }

    /// Every page's label, in page order. Asking a page for its label makes
    /// PDFKit build the PDFPage, which across 2,000 pages is a noticeable
    /// pause, so a file whose catalog has no labels that could differ from
    /// the page numbers -- most of them -- is answered without touching a page.
    static func pageLabels(of pdf: PDFDocument) -> [String?] {
        guard pageLabelsMayDiffer(in: pdf) else { return Array(repeating: nil, count: pdf.pageCount) }
        return (0..<pdf.pageCount).map { pdf.page(at: $0)?.label }
    }

    /// Whether any page can carry a label other than its own number, decided
    /// from the catalog's /PageLabels without building a page: false with no
    /// /PageLabels at all, or with only ranges that restate the numbers (the
    /// "0 << /S /D >>" many generated PDFs carry). Anything this does not
    /// read -- a tree split into /Kids, an odd entry, an unreadable catalog --
    /// counts as true, and PDFKit's own labels decide.
    static func pageLabelsMayDiffer(in pdf: PDFDocument) -> Bool {
        guard let catalog = pdf.documentRef?.catalog else { return true }
        var object: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(catalog, "PageLabels", &object) else { return false }
        var tree: CGPDFDictionaryRef?
        var nums: CGPDFArrayRef?
        guard CGPDFDictionaryGetDictionary(catalog, "PageLabels", &tree), let tree,
              CGPDFDictionaryGetArray(tree, "Nums", &nums), let nums
        else { return true }
        var ranges: [PageReadout.LabelRange] = []
        let count = CGPDFArrayGetCount(nums)
        guard count % 2 == 0 else { return true }
        for slot in stride(from: 0, to: count, by: 2) {
            var start: CGPDFInteger = 0
            var entry: CGPDFDictionaryRef?
            guard CGPDFArrayGetInteger(nums, slot, &start),
                  CGPDFArrayGetDictionary(nums, slot + 1, &entry), let entry
            else { return true }
            var style: UnsafePointer<CChar>?
            var prefix: CGPDFStringRef?
            var first: CGPDFInteger = 1
            _ = CGPDFDictionaryGetName(entry, "S", &style)
            _ = CGPDFDictionaryGetString(entry, "P", &prefix)
            _ = CGPDFDictionaryGetInteger(entry, "St", &first)
            ranges.append(PageReadout.LabelRange(
                start: start,
                style: style.map { String(cString: $0) },
                prefix: prefix.flatMap { CGPDFStringCopyTextString($0) as String? } ?? "",
                firstNumber: first))
        }
        return !PageReadout.onlyRestatesPageNumbers(ranges)
    }

    /// No outline sync here: the reader only ever lays pages out continuously,
    /// so a page change is always a scroll too, and `scrollGeometryChanged`
    /// syncs within 50 ms. Syncing here as well did the work twice.
    @objc private func pageChanged() {
        updatePageField()
        position.save()
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        guard (obj.object as? NSTextField) === pageField else { return }
        pageField.drawsBackground = true
        pageField.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18)
        pageIndicator?.applyEditingBorder()
        pageField.currentEditor()?.selectAll(nil)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard (obj.object as? NSTextField) === pageField else { return }
        endPageEdit()
    }

    // The search field's action is what normally restarts the find, but a
    // cancel-button click that AppKit swallows into a search interaction can
    // empty the field without sending it. Any route to an empty field resets.
    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, ownsSearchField(field) else { return }
        synchronizeSearchQuery(field.stringValue)
        if field.stringValue.isEmpty { clearSearch() }
    }

    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        guard ownsSearchField(sender), sender.stringValue.isEmpty else { return }
        clearSearch()
    }

    /// Clearing the query also dismisses its results pane. Do this at the
    /// input boundary: FindController clears its matches for a new query and
    /// Markdown reload too, and those must leave the sidebar open.
    private func clearSearch() {
        synchronizeSearchQuery("")
        if !findController.lastQuery.isEmpty { findController.startFind("") }
        if sidebarVC.showsSearchResults {
            sidebarItem?.isCollapsed = true
            sidebarVC.mode = Prefs.sidebarMode
        }
    }

    // MARK: Toolbar delegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // The match count and the previous/next control are not here: they are
        // inserted only while a search is actually returning something (see
        // `setSearchResultsVisible`), so an idle toolbar shows no empty capsule
        // where the count would go.
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, .pageIndicator,
         .flexibleSpace, .search]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, .pageIndicator,
         .flexibleSpace, .search, .searchCount, .searchNav]
    }

    /// Show or hide the match count and the previous/next control together, by
    /// inserting them right after the search field or removing them. They carry
    /// no useful state when no search is running, and an empty fixed-width count
    /// capsule sitting in the toolbar the rest of the time reads as clutter.
    private func setSearchResultsVisible(_ visible: Bool) {
        guard let toolbar = window?.toolbar else { return }
        func index(of id: NSToolbarItem.Identifier) -> Int? {
            toolbar.items.firstIndex { $0.itemIdentifier == id }
        }
        if visible {
            if index(of: .searchCount) == nil, let after = index(of: .search) {
                toolbar.insertItem(withItemIdentifier: .searchCount, at: after + 1)
            }
            if index(of: .searchNav) == nil, let after = index(of: .searchCount) {
                toolbar.insertItem(withItemIdentifier: .searchNav, at: after + 1)
            }
            // The control is rebuilt each time it is inserted, so re-assert the
            // step state the find controller last reported.
            searchNavControl?.isEnabled = searchCanStep
        } else {
            for id in [NSToolbarItem.Identifier.searchNav, .searchCount] {
                if let idx = index(of: id) { toolbar.removeItem(at: idx) }
            }
        }
    }

    func toolbar(_ toolbar: NSToolbar,
                 itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch itemIdentifier {
        case .pageIndicator:
            return makePageIndicatorItem()
        case .search:
            let item = NSSearchToolbarItem(itemIdentifier: .search)
            item.preferredWidthForSearchField = 180
            item.resignsFirstResponderWithCancel = true
            let field = item.searchField
            field.stringValue = sidebarVC.searchResults.queryField.stringValue
            field.delegate = self
            field.sendsWholeSearchString = false
            field.sendsSearchStringImmediately = false
            field.target = self
            field.action = #selector(searchChanged(_:))
            searchItem = item
            return item
        case .searchCount:
            return makeSearchCountItem()
        case .searchNav:
            return makeSearchNavItem()
        default:
            return nil
        }
    }

    // MARK: Find

    private var searchField: NSSearchField? { searchItem?.searchField }

    private func ownsSearchField(_ field: NSSearchField) -> Bool {
        field === searchField || field === sidebarVC.searchResults.queryField
    }

    private func synchronizeSearchQuery(_ query: String) {
        for field in [searchField, sidebarVC.searchResults.queryField].compactMap({ $0 }) {
            if field.stringValue != query { field.stringValue = query }
        }
    }

    private func makeSearchCountItem() -> NSToolbarItem {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize,
                                                    weight: .regular)
        searchCountLabel.font = font
        searchCountLabel.textColor = .secondaryLabelColor
        searchCountLabel.alignment = .center
        searchCountLabel.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(searchCountLabel)
        // Fixed width, sized for the widest readout: a capsule that grows and
        // shrinks shifts the search field sideways, and the cancel button
        // moves out from under a pointer that was aiming at it.
        let widest = ["No matches", "Match 9999 of 9999", "9999 matches…"]
            .map { $0.size(withAttributes: [.font: font]).width }
            .max() ?? 56

        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 22),
            container.widthAnchor.constraint(equalToConstant: ceil(widest) + 20),
            searchCountLabel.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            searchCountLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])

        let item = NSToolbarItem(itemIdentifier: .searchCount)
        item.label = "Matches"
        item.paletteLabel = "Matches"
        item.view = container
        // The last thing on the row to be evicted, hence `.user` rather than
        // `.high`: among items of equal priority AppKit evicts from the
        // trailing end, where the count sits, and a view-based item in the
        // overflow menu shows only its label ("Matches"), never the number.
        item.visibilityPriority = .user
        return item
    }

    /// Previous / next match, mirroring ⇧⌘G / ⌘G. Greyed out until a search
    /// has produced matches.
    private func makeSearchNavItem() -> NSToolbarItem {
        let control = NSSegmentedControl(
            images: [
                NSImage(systemSymbolName: "chevron.up", accessibilityDescription: "Previous match")!,
                NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Next match")!
            ],
            trackingMode: .momentary,
            target: self,
            action: #selector(searchNavClicked(_:))
        )
        control.segmentStyle = .separated
        control.setToolTip("Previous match (\u{21E7}\u{2318}G)", forSegment: 0)
        control.setToolTip("Next match (\u{2318}G)", forSegment: 1)
        control.isEnabled = false
        searchNavControl = control

        let item = NSToolbarItem(itemIdentifier: .searchNav)
        item.label = "Previous/Next"
        item.paletteLabel = "Previous/Next Match"
        item.view = control
        // Least valuable on the row, so first to overflow: the count keeps its
        // place and Cmd-G / Shift-Cmd-G still step through the matches.
        item.visibilityPriority = .standard
        return item
    }

    @objc private func searchNavClicked(_ sender: NSSegmentedControl) {
        sender.selectedSegment == 0 ? findPrevious(sender) : findNext(sender)
    }

    @objc func searchChanged(_ sender: NSSearchField) {
        synchronizeSearchQuery(sender.stringValue)
        guard !sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            clearSearch()
            return
        }
        // Not `startFind`: the field re-sends its action with the same text
        // when editing ends, and restarting the search would jump the reader
        // back to the first match.
        if findController.search(sender.stringValue), !findController.lastQuery.isEmpty {
            showSearchResults(nil)
        }
    }

    @objc func findNext(_ sender: Any?) {
        step(by: 1)
    }

    @objc func findPrevious(_ sender: Any?) {
        step(by: -1)
    }

    private func step(by delta: Int) {
        // False means the reader has already searched for exactly this and it
        // came up empty; there is nowhere to step to.
        if !findController.step(by: delta, query: sidebarVC.searchResults.queryField.stringValue) {
            NSSound.beep()
        }
    }

    // MARK: FindControllerDelegate

    func findControllerDidClear(_ controller: FindController) {
        readerVC.findMatchIndicator.clear()
        setSearchResultsVisible(false)
        sidebarVC.searchResults.update([], current: 0)
        pdfView.highlightedSelections = nil
        pdfView.setFindMatches([], current: 0)
        // Clear any native selection as well as the custom find marker.
        pdfView.setCurrentSelection(nil, animate: false)
    }

    func findController(_ controller: FindController,
                        didUpdate matches: [PDFSelection],
                        current: Int,
                        inProgress: Bool) {
        sidebarVC.searchResults.update(matches, current: current)
        applyHighlights()
    }

    func findController(_ controller: FindController,
                        show selection: PDFSelection,
                        at index: Int) {
        sidebarVC.searchResults.select(index)
        let limited = controller.matches.count > SearchResultsViewController.liveHighlightLimit
        if limited { applyHighlights() }
        if readerVC.isInverted {
            // PDFKit would paint its own selection wash over our reverse-video
            // box, and inverted it comes out olive. Scroll to the match, then
            // drop the selection and let the drawn box mark it.
            pdfView.go(to: selection)
            pdfView.setCurrentSelection(nil, animate: false)
            pdfView.setCurrentMatchIndex(limited ? 0 : index)
        } else {
            pdfView.setCurrentSelection(nil, animate: false)
            pdfView.go(to: selection)
        }
        readerVC.findMatchIndicator.show(selection)
    }

    func findController(_ controller: FindController, canStep: Bool) {
        searchCanStep = canStep
        searchNavControl?.isEnabled = canStep
    }

    func findControllerCountDidChange(_ controller: FindController) {
        sidebarVC.searchResults.updateStatus(query: controller.lastQuery,
                                             count: controller.matches.count,
                                             inProgress: controller.findInProgress)
        if controller.countText.isEmpty || controller.matches.isEmpty {
            searchCountLabel.stringValue = controller.countText
        } else if controller.findInProgress {
            let count = controller.matches.count
            searchCountLabel.stringValue = "\(count) " + (count == 1 ? "match…" : "matches…")
        } else {
            searchCountLabel.stringValue = "Match " + controller.countText
        }
        // The count and the nav control belong on the row exactly when there is
        // a count to show -- a running search, matching or not -- and nowhere
        // else.
        setSearchResultsVisible(!controller.countText.isEmpty)
    }

    @objc func focusSearch(_ sender: Any?) {
        showSearchResults(nil)
        searchItem?.beginSearchInteraction()
    }

    @objc func focusSidebarSearch(_ sender: Any?) {
        showSearchResults(nil)
        window?.makeFirstResponder(sidebarVC.searchResults.queryField)
        sidebarVC.searchResults.queryField.currentEditor()?.selectAll(nil)
    }

    @objc func useSelectionForFind(_ sender: Any?) {
        guard let text = pdfView.currentSelection?.string, !text.isEmpty else { return }
        synchronizeSearchQuery(text)
        findController.startFind(text)
        showSearchResults(nil)
    }

    @objc func focusPageField(_ sender: Any?) {
        beginPageEdit()
    }

    // MARK: Field editing

    func control(_ control: NSControl, textView: NSTextView,
                 doCommandBy commandSelector: Selector) -> Bool {
        if control is NSSearchField {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                synchronizeSearchQuery(control.stringValue)
                // Through `step`, which starts a search only when the query is
                // new: Return on a search still running waits for it, and on one
                // that found nothing beeps instead of scanning the file again.
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                    findPrevious(nil)
                } else {
                    findNext(nil)
                }
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                control.stringValue = ""
                clearSearch()
                searchItem?.endSearchInteraction()
                window?.makeFirstResponder(pdfView)
                return true
            default:
                return false
            }
        }

        if control === pageField {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                commitPageField()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                endPageEdit()
                window?.makeFirstResponder(pdfView)
                return true
            default:
                return false
            }
        }

        return false
    }

    // MARK: Window / tabs

    /// Set by the first `showWindow`. AppKit calls `showWindow` again every
    /// time a document that is already open is opened again (Finder, Open
    /// Recent, the Recents picker, a glassine: link), and the window's own
    /// state cannot tell the two apart: a minimised window is not visible.
    private var didShowOnce = false

    override func showWindow(_ sender: Any?) {
        let firstShow = !didShowOnce
        didShowOnce = true
        if firstShow, let window, !window.isVisible {
            // Front-to-back: adopt the frontmost existing reader window as tab host.
            let host = NSApp.orderedWindows.first {
                $0 !== window && $0.isVisible && !$0.isMiniaturized
                    && $0.tabbingIdentifier == window.tabbingIdentifier
            }
            host?.addTabbedWindow(window, ordered: .above)
            // Joining a tab group re-lays the split view out and loses the
            // collapsed state set at init, so assert it again here.
            sidebarItem?.isCollapsed = true
        }

        super.showWindow(sender)
        // Not left to the app delegate's didBecomeKey observer: a document
        // opened while Glassine is in the background never becomes key, and the
        // Recents window would sit there behind it until it did.
        RecentsWindowController.shared.hide()
        // Apply the appearance after joining the tab group.
        applyWindowAppearance()
        // Opened again: bringing it forward is all. The rest would reload and
        // re-expand the outline, take focus from the field the reader was
        // typing in and restart Reader Mode's analysis.
        guard firstShow else { return }
        window?.makeFirstResponder(pdfView)
        // A plain PDF is never installed through documentDidReplacePDF, so this
        // is the one chance to read its outline; a Markdown document has no PDF
        // yet and picks its mode up when the first render lands.
        if pdfView.document != nil {
            sidebarVC.documentDidChange(isContinuousMarkdown: showsProgress)
        }
        observeScrollGeometry()
        restorePositionIfNeeded()
        readerMode.documentDidChange()
    }

    // MARK: Sidebar mode

    @objc private func documentDidUnlock(_ notification: Notification) {
        guard let pdf = notification.object as? PDFDocument, pdf === pdfView.document else { return }
        // Same document object, but its labels were unreadable until now.
        pageJump = nil
        labelsMayDifferDocument = nil
        sidebarVC.documentDidChange(isContinuousMarkdown: showsProgress)
        // The capsule was sized for a page count of 0 while the PDF was locked,
        // and without its labels; the readout below re-reads the current one.
        updateIndicatorMode()
        updatePageField()
        observeScrollGeometry()
        restorePositionIfNeeded()
        readerMode.documentDidChange()
    }

    @objc private func highlightsChanged(_ notification: Notification) {
        sidebarVC.highlights.refresh()
        let pages = notification.userInfo?["pages"] as? [PDFPage] ?? pdfView.visiblePages
        readerMode.annotationsDidChange(on: pages)
        for page in pages { pdfView.annotationsChanged(on: page) }
        pdfView.needsDisplay = true
    }

    @objc func showHighlights(_ sender: Any?) {
        sidebarVC.showHighlights()
        sidebarItem?.isCollapsed = false
    }

    /// True from the moment a Markdown document starts typesetting its print
    /// copy until that typeset finishes, whichever way. The render queue drops
    /// only a job still waiting, so a second Print during a typeset already
    /// under way would be typeset too and open a second print panel.
    private(set) var isPreparingPrint = false

    /// The window owns Print so PDFKit cannot intercept it when the page view,
    /// sidebar, or a text field has focus.
    @objc func printReaderDocument(_ sender: Any?) {
        guard glassineDocument.canPrint, !isPreparingPrint else { return }
        guard glassineDocument.needsPaginatedOutput else {
            // Print workers cannot inherit the thread-local output guard.
            // Give them a detached copy with original bounds and no find ink.
            guard let document = glassineDocument.documentForPrinting() else {
                glassineDocument.presentError(Self.printPreparationError)
                return
            }
            runPrintOperation(for: document)
            return
        }
        isPreparingPrint = true
        glassineDocument.paginatedDocumentForOutput(purpose: "print") { [weak self] result in
            self?.isPreparingPrint = false
            switch result {
            case .success(let document):
                self?.runPrintOperation(for: document)
            case .failure(MarkdownRenderError.superseded):
                // Dropped from the queue for a newer job with the same key.
                break
            case .failure(let error):
                self?.glassineDocument.presentError(error)
            }
        }
    }

    private func runPrintOperation(for document: PDFDocument) {
        // Match PDFView's default scale and avoid adding a second margin inset
        // to Markdown already typeset to the paper size.
        guard let operation = document.printOperation(for: NSPrintInfo.shared,
                                                      scalingMode: .pageScaleNone,
                                                      autoRotate: true) else {
            glassineDocument.presentError(Self.printPreparationError)
            return
        }
        if let window {
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            operation.run()
        }
    }

    private static let printPreparationError = NSError(
        domain: "com.epps.Glassine.Printing", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Glassine could not prepare this document for printing."])

    @objc private func readerScaleChanged() { readerMode.scaleDidChange() }

    @objc func toggleReaderMode(_ sender: Any?) { readerMode.toggle() }

    @objc func showReaderModeMargins(_ sender: Any?) {
        guard readerMode.isEnabled, let window, window.attachedSheet == nil else { return }
        let controller = ReaderModeSettingsController(settings: readerMode.settings) { [weak self] in
            self?.readerMode.update($0)
        }
        guard let sheet = controller.window else { return }
        readerModeSettingsController = controller
        window.beginSheet(sheet) { [weak self] _ in self?.readerModeSettingsController = nil }
    }

    @objc func showSearchResults(_ sender: Any?) {
        sidebarVC.showSearchResults()
        sidebarItem?.isCollapsed = false
    }

    @objc func showThumbnails(_ sender: Any?) {
        guard !showsProgress else { return }
        setSidebarMode(.thumbnails)
    }

    @objc func showOutline(_ sender: Any?) { setSidebarMode(.outline) }

    private func setSidebarMode(_ mode: SidebarMode) {
        if !showsProgress { Prefs.sidebarMode = mode }
        sidebarVC.mode = mode
        if sidebarItem?.isCollapsed == true {
            sidebarItem?.animator().isCollapsed = false
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(printReaderDocument(_:)):
            return glassineDocument.canPrint
        case #selector(toggleReaderMode(_:)):
            menuItem.state = readerMode.isEnabled ? .on : .off
            return readerMode.isAvailable
        case #selector(showReaderModeMargins(_:)):
            return readerMode.isEnabled
        case #selector(showThumbnails(_:)):
            menuItem.state = !sidebarVC.showsSearchResults && !sidebarVC.showsHighlights && sidebarVC.mode == .thumbnails ? .on : .off
            return !showsProgress
        case #selector(showOutline(_:)):
            menuItem.state = !sidebarVC.showsSearchResults && !sidebarVC.showsHighlights && sidebarVC.mode == .outline ? .on : .off
            return sidebarVC.canShowOutline
        case #selector(showSearchResults(_:)):
            menuItem.state = sidebarVC.showsSearchResults ? .on : .off
        case #selector(showHighlights(_:)):
            menuItem.state = sidebarVC.showsHighlights ? .on : .off
            return glassineDocument.kind == .pdf
        case #selector(focusPageField(_:)):
            // In a continuous document this edits the progress percentage
            // instead, so the only thing that disables it is having no document.
            return pageCount > 0
        case #selector(findNext(_:)), #selector(findPrevious(_:)):
            // With neither matches nor a query, a step has nothing to do.
            return !findController.matches.isEmpty
                || !sidebarVC.searchResults.queryField.stringValue
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case #selector(useSelectionForFind(_:)):
            return pdfView.currentSelection?.string?.isEmpty == false
        default:
            break
        }
        return true
    }

    /// A new tab is a start tab -- the recents picker, in the tab, rather than
    /// an Open panel in front of the window. Implementing this is also what
    /// makes AppKit show the "+" button in the tab bar.
    override func newWindowForTab(_ sender: Any?) {
        StartTabWindowController.present(besides: window)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard !didSettleSidebar else { return }
        didSettleSidebar = true
        sidebarItem?.isCollapsed = true
    }

    func windowWillClose(_ notification: Notification) {
        heldReplacementTimer?.invalidate()
        heldReplacementTimer = nil
        heldReplacement = nil
        documentsOutlivingPress.removeAll()
        findController.stop()
        position.saveOnClose()
        // A document swapped in by a reload may still have PDFKit layout timers
        // pending for pages not yet drawn. Left attached, they fire after the
        // GlassineDocument (the PDFDocument's page-class delegate) is gone, and
        // PDFKit throws building a page it can no longer make. Detach first,
        // after the position has been saved from it.
        pdfView.document = nil
    }

    // MARK: Reading position

    private func restorePositionIfNeeded() {
        position.restoreIfNeeded { [weak self] in self?.updatePageField() }
    }

    // MARK: Document replacement (Markdown render / reload)

    /// Where the reader is, by heading -- what the document records before it
    /// throws the current pagination away and re-renders.
    @MainActor
    var readingAnchor: ReadingAnchor? { ReadingAnchor.capture(from: pdfView) }

    @objc private func documentDidReplacePDF(_ note: Notification) {
        guard glassineDocument.pdf != nil else { return }
        let initial = (note.userInfo?["initial"] as? Bool) ?? false
        let anchor = note.userInfo?["anchor"] as? ReadingAnchor
        // A later render while one is held: install the newest, with the
        // newest anchor (the reader has stayed on the held document's page).
        if let held = heldReplacement {
            heldReplacement = (held.initial || initial, anchor ?? held.anchor)
            return
        }
        if pdfView.document != nil, isPressInProgress() {
            holdReplacement(initial: initial, anchor: anchor)
            return
        }
        applyReplacement(initial: initial, anchor: anchor)
    }

    private func applyReplacement(initial: Bool, anchor: ReadingAnchor?) {
        guard let replacement = glassineDocument.pdf else { return }
        if let stats = glassineDocument.markdownStats {
            window?.subtitle = "\(stats.words.formatted(.number)) words"
        }
        let outgoing = pdfView.document
        installDocument(replacement,
                        target: position.targetForInstall(initial: initial),
                        anchor: anchor)
        // A forced swap keeps the outgoing document alive until an install
        // with no press, so a reference the selection manager still holds
        // cannot dangle.
        if isPressInProgress(), let outgoing, outgoing !== replacement {
            documentsOutlivingPress.append(outgoing)
        } else {
            documentsOutlivingPress.removeAll()
        }
    }

    // MARK: Holding a replacement while a press is in progress

    /// A re-rendered or reloaded PDF that arrived while a click or drag was in
    /// progress on the page, waiting for the press to end.
    ///
    /// On macOS 27 PDFKit selects text through AppKit's `NSTextSelectionManager`,
    /// which keeps an unretained reference into the document for the length of
    /// the press. Swapping the document mid-drag freed it, and the press ending
    /// crashed in `-[NSTextSelectionManager _updateSelectionFromGesture:...]`
    /// (`objc_retain` on a freed object; 1.13.0, 2026-11-28, a Markdown file
    /// saved by another program while Dan was selecting in it).
    private var heldReplacement: (initial: Bool, anchor: ReadingAnchor?)?
    private var heldReplacementTimer: Timer?
    /// Documents swapped out while a press was still reported, kept until an
    /// install happens with no press in progress.
    private var documentsOutlivingPress: [PDFDocument] = []

    /// How long a replacement waits on the recognizers' word alone. Past this
    /// limit the hold continues only while a mouse button is physically down;
    /// the limit exists so a gesture recognizer stuck in a began state cannot
    /// freeze the view on an old revision forever. A variable so tests can
    /// shorten it.
    var replacementHoldLimit: TimeInterval = 10

    /// True while a click, drag or touch that began on the reader view is
    /// still going. A seam for tests, which cannot hold a real mouse button.
    lazy var isPressInProgress: () -> Bool = { [weak self] in
        guard let self, let window = self.window else { return false }
        let view = self.pdfView
        func busy(_ view: NSView) -> Bool {
            view.gestureRecognizers.contains { $0.state == .began || $0.state == .changed }
                || view.subviews.contains(where: busy)
        }
        if busy(view) { return true }
        // A press PDFKit's recognizers have not yet claimed (still `.possible`)
        // already has the selection manager tracking it.
        guard NSEvent.pressedMouseButtons & 1 != 0, window.isKeyWindow else { return false }
        let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return view.bounds.contains(point)
    }

    /// Whether any mouse button is physically down: the hardware's own answer,
    /// independent of recognizer state. A seam for tests.
    lazy var isPhysicalPressActive: () -> Bool = { NSEvent.pressedMouseButtons != 0 }

    private func holdReplacement(initial: Bool, anchor: ReadingAnchor?) {
        heldReplacement = (initial, anchor)
        let deadline = Date().addingTimeInterval(replacementHoldLimit)
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.isPressInProgress() {
                    self.releaseHeldReplacement()
                } else if Date() < deadline {
                    return
                } else if self.isPhysicalPressActive() {
                    // A real press, however long: swapping now is the crash.
                    return
                } else {
                    // A press reported with no button down: a stuck recognizer,
                    // or an input PDFKit tracks without a mouse button.
                    self.cancelActiveRecognizers()
                    self.releaseHeldReplacement()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        heldReplacementTimer = timer
    }

    /// Cancel every recognizer on the reader view that reports a press in
    /// progress; disabling a recognizer cancels it. Done while the old document
    /// is still installed, so whatever the cancellation touches is still alive.
    private func cancelActiveRecognizers() {
        func cancel(in view: NSView) {
            for recognizer in view.gestureRecognizers
            where recognizer.state == .began || recognizer.state == .changed {
                recognizer.isEnabled = false
                recognizer.isEnabled = true
            }
            view.subviews.forEach(cancel(in:))
        }
        cancel(in: pdfView)
    }

    private func releaseHeldReplacement() {
        heldReplacementTimer?.invalidate()
        heldReplacementTimer = nil
        guard let held = heldReplacement else { return }
        heldReplacement = nil
        applyReplacement(initial: held.initial, anchor: held.anchor)
    }

    /// Whether a replacement is waiting for a press to end. For tests.
    var isHoldingReplacement: Bool { heldReplacement != nil }

    /// Swap in a freshly rendered PDF, keeping the reading position, the page
    /// indicator, and any active search.
    ///
    /// `anchor` is the heading the reader was under before the re-render. When
    /// it can be found again in the new outline it *replaces* `target`: the page
    /// index and point in `target` describe a pagination that no longer exists
    /// (and, going Pages → Continuous, one that has collapsed to a single page).
    /// It still goes through `position.aim`, so the restore gates and
    /// `lastInstallTarget` behave exactly as they do for any other install.
    private func installDocument(_ replacement: PDFDocument,
                                 target: Prefs.Position?,
                                 anchor: ReadingAnchor? = nil) {
        // Assigning a document makes PDFView lay out and report page 1; without
        // this those reports would overwrite the position we are restoring.
        position.beginInstall()

        // Every PDFSelection we hold points into the document about to go away.
        findController.reset(for: replacement)

        isInstallingDocument = true
        pdfView.document = replacement
        readerMode.documentDidChange()
        isInstallingDocument = false
        sidebarVC.documentDidChange(isContinuousMarkdown: showsProgress)
        observeScrollGeometry()
        updateIndicatorMode()
        updatePageField()

        let aimed = anchor?.position(in: replacement) ?? target
        position.aim(in: replacement, target: aimed) { [weak self] in
            self?.finishInstall(rerunFind: true)
        }
    }

    /// `rerunFind` is true when a *new* document has just been installed and
    /// every held `PDFSelection` points into the old one; false when only the
    /// page geometry changed (Reader Mode, a live resize) and the matches are
    /// still good.
    private func finishInstall(rerunFind: Bool) {
        position.finishInstall()
        // The document view only exists once PDFView has laid the new document
        // out, which the install's jump has just forced.
        observeScrollGeometry()
        updatePageField()
        // Swapping the document can leave the window itself as first responder,
        // and the next activation then hands focus to the first key view it
        // finds -- which is in the toolbar, not the page.
        if let window, window.firstResponder === window || window.firstResponder == nil {
            window.makeFirstResponder(pdfView)
        }
        guard rerunFind else {
            if !findController.matches.isEmpty { applyHighlights() }
            return
        }
        // Re-run the search against the new document, without letting match 1
        // pull the view away from where the reader was.
        let query = findController.lastQuery
        if !query.isEmpty { findController.startFind(query, suppressFirstScroll: true) }
    }
}
