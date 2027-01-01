import AppKit
import GlassineCore
import PDFKit

/// Keep Image Colors: photographs drawn in their own colours over the inverted
/// page.
///
/// The page is inverted by a layer filter on the PDF view, and Core Animation
/// cannot exempt a region inside a filtered view. So this transparent view
/// sits above the PDF view as a sibling (outside the filter) and draws, at each
/// photograph's place on screen, that region of the page rendered the way light
/// mode shows it. Which images qualify, and the content-stream scan that finds
/// them, live in `ImageHoldout` (Core).
///
/// It has to stay registered with PDFKit's page drawing through every scroll,
/// zoom and resize, so every update is synchronous with the change that caused
/// it: layers move in the same Core Animation transaction as the clip view,
/// and only the bitmaps are made on a worker. Measured on a 120 Hz display,
/// at most 2 device pixels apart on any frame (see HANDOFF).
final class ImageHoldoutOverlay: NSView {

    /// Bitmaps kept for reuse. Settable for the tests.
    var cacheBudget = 128 << 20
    private static let maximumBitmapSide: CGFloat = 4096
    /// The classifier gets a small rendering; it shrinks it further itself.
    private static let classifierSide: CGFloat = 128
    /// How long a zoom has to rest before images are redrawn for the new
    /// scale. Until then the previous bitmap is stretched, which is invisible
    /// while the zoom is moving and costs nothing.
    private static let settleDelay = 0.25
    private static let matchBoxAlpha: CGFloat = 0.35
    private static let currentMatchOutline: CGFloat = 1.5

    private weak var pdfView: ReaderPDFView?
    /// The objects observed for scrolling, kept so a second `observeScrollView`
    /// can take the earlier registrations off first.
    private weak var scrollView: NSScrollView?
    private weak var observedClipView: NSClipView?
    private weak var observedDocumentView: NSView?

    /// Dark Mode Brightness. The photograph is laid over black at this
    /// opacity, so it dims the way the page's own content does.
    var brightness: CGFloat = 1 {
        didSet { if brightness != oldValue { reposition() } }
    }

    /// The find-match colour as the page shows it on screen: `ReaderPage.matchInk`
    /// put through the page's current filter chain, so a match straddling a
    /// photograph's edge is one colour at any paper and brightness.
    var findInk = CGColor(srgbRed: 0x69 / 255, green: 0xE1 / 255, blue: 0x70 / 255, alpha: 1) {
        didSet { if findInk != oldValue { reposition() } }
    }

    private struct ImageKey: Hashable {
        let page: ObjectIdentifier
        let index: Int
    }

    /// What one page holds: its pictures in page space (before any box is
    /// applied), and for each the classifier's verdict once it has run.
    private final class PageImages {
        let rects: [CGRect]
        var isPhotograph: [Bool?]
        /// Changes when the page's visible markup changes, which is baked
        /// into the bitmaps.
        var annotationStamp: Int

        init(rects: [CGRect], annotationStamp: Int) {
            self.rects = rects
            isPhotograph = Array(repeating: nil, count: rects.count)
            self.annotationStamp = annotationStamp
        }
    }

    private struct Bitmap {
        let image: CGImage
        let pixelSize: CGSize
        let rotation: Int
        /// The part of the picture drawn, in page space: it changes with the box.
        let rect: CGRect
        let annotationStamp: Int
        var lastUse: Int
        var bytes: Int { image.bytesPerRow * image.height }
    }

    /// A render that produced nothing, not retried until something about it changes.
    private struct Attempt: Equatable {
        let pixelSize: CGSize
        let rotation: Int
        let rect: CGRect
    }

    /// One held-out picture on screen: a black backing that clips, carrying
    /// the bitmap (at `brightness` opacity), then any text selection and find
    /// boxes crossing it.
    private final class Holdout {
        let backing = CALayer()
        let image = CALayer()
        var selectionBoxes: [CALayer] = []
        var findBoxes: [CALayer] = []

        init() {
            backing.backgroundColor = CGColor(gray: 0, alpha: 1)
            backing.masksToBounds = true
            image.contentsGravity = .resize
            backing.addSublayer(image)
        }
    }

    private var pageImages: [ObjectIdentifier: PageImages] = [:]
    private var scanning: Set<ObjectIdentifier> = []
    private var bitmaps: [ImageKey: Bitmap] = [:]
    private var cacheBytes = 0
    private var useClock = 0
    private var rendering: Set<ImageKey> = []
    private var failed: [ImageKey: Attempt] = [:]
    /// The pictures the last pass showed or drew ahead. The cache never drops
    /// these: dropping one would only have it drawn again at once.
    private var protectedKeys: Set<ImageKey> = []
    /// Bumped whenever the document changes, so work started for the old
    /// pages is dropped when it comes back.
    private var generation = 0
    /// One worker per overlay, so one per document view. Only CoreGraphics
    /// runs here, on a `CGPDFPage` captured on the main thread: the pattern
    /// `ReaderContentBounds` uses, which keeps PDFKit itself on the main thread.
    private let worker = DispatchQueue(label: "com.epps.Glassine.image-holdout", qos: .userInitiated)

    /// Clipped to the scroll view's clip view, so nothing covers the scroll bars.
    private let contentLayer = CALayer()
    /// One clipping layer per visible page, so nothing draws past a page edge.
    private var pageLayers: [ObjectIdentifier: CALayer] = [:]
    private var holdouts: [ImageKey: Holdout] = [:]
    private var settleWork: DispatchWorkItem?
    private var repositionQueued = false
    /// The current text selection's line rectangles by page, worked out once
    /// per selection change; nil when stale.
    private var selectionLines: [ObjectIdentifier: [CGRect]]?

    #if DEBUG
    private(set) var debugRepositionCount = 0
    private(set) var debugRenderCount = 0
    var debugShownCount: Int { holdouts.count }
    var debugCacheBytes: Int { cacheBytes }
    var debugSelectionBoxCount: Int { holdouts.values.reduce(0) { $0 + $1.selectionBoxes.count } }
    /// Makes every full-size render come back empty, as a failed one would.
    var debugFailRenders = false
    #endif

    init(pdfView: ReaderPDFView) {
        self.pdfView = pdfView
        super.init(frame: pdfView.frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layerContentsRedrawPolicy = .never
        contentLayer.masksToBounds = true
        layer?.addSublayer(contentLayer)
        translatesAutoresizingMaskIntoConstraints = false
        pdfView.imageHoldout = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { NotificationCenter.default.removeObserver(self) }

    func pinEdges(to view: NSView) {
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: view.leadingAnchor),
            trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topAnchor.constraint(equalTo: view.topAnchor),
            bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    // Clicks, drags and the pointer all belong to the PDF view underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }
    override func isAccessibilityElement() -> Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        scrollView = nil
        observedClipView = nil
        observedDocumentView = nil
        settleWork?.cancel()
        guard window != nil else {
            if superview == nil, pdfView?.imageHoldout === self { pdfView?.imageHoldout = nil }
            return
        }
        observe()
        reposition()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        reposition()
    }

    // MARK: Following the page

    private func observe() {
        guard let pdfView, let window else { return }
        let center = NotificationCenter.default
        let follow = #selector(geometryChanged(_:))
        for name: Notification.Name in [.PDFViewScaleChanged, .PDFViewVisiblePagesChanged,
                                        .PDFViewPageChanged, .PDFViewDisplayBoxChanged] {
            center.addObserver(self, selector: follow, name: name, object: pdfView)
        }
        center.addObserver(self, selector: #selector(documentChanged(_:)),
                           name: .PDFViewDocumentChanged, object: pdfView)
        center.addObserver(self, selector: #selector(selectionChanged(_:)),
                           name: .PDFViewSelectionChanged, object: pdfView)
        // A resting point after a gesture, a new screen or a new backing scale
        // gets one more full pass: a cheap guard against any change PDFKit
        // makes without a notification.
        center.addObserver(self, selector: follow,
                           name: NSWindow.didChangeBackingPropertiesNotification, object: window)
        center.addObserver(self, selector: follow, name: NSWindow.didChangeScreenNotification, object: window)
        // PDFKit greys the selection when the window stops being key.
        center.addObserver(self, selector: follow, name: NSWindow.didBecomeKeyNotification, object: window)
        center.addObserver(self, selector: follow, name: NSWindow.didResignKeyNotification, object: window)
        observeScrollView()
    }

    /// PDFView scrolls with a private NSScrollView; its clip view's bounds
    /// change on every scroll and zoom step, before the frame is drawn. Called
    /// again on every document change, which may or may not bring new views,
    /// so the earlier registrations always come off first.
    private func observeScrollView() {
        guard let pdfView, let scrollView = Self.scrollView(in: pdfView) else { return }
        let center = NotificationCenter.default
        for old in [self.scrollView, observedClipView, observedDocumentView] as [NSView?] {
            if let old { center.removeObserver(self, name: nil, object: old) }
        }
        self.scrollView = scrollView
        observedClipView = scrollView.contentView
        observedDocumentView = scrollView.documentView
        let follow = #selector(geometryChanged(_:))
        scrollView.contentView.postsBoundsChangedNotifications = true
        center.addObserver(self, selector: follow, name: NSView.boundsDidChangeNotification,
                           object: scrollView.contentView)
        if let documentView = scrollView.documentView {
            documentView.postsFrameChangedNotifications = true
            center.addObserver(self, selector: follow, name: NSView.frameDidChangeNotification,
                               object: documentView)
        }
        for name in [NSScrollView.didLiveScrollNotification, NSScrollView.didEndLiveScrollNotification,
                     NSScrollView.didEndLiveMagnifyNotification] {
            center.addObserver(self, selector: follow, name: name, object: scrollView)
        }
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        for subview in view.subviews {
            if let scrollView = subview as? NSScrollView { return scrollView }
            if let found = scrollView(in: subview) { return found }
        }
        return nil
    }

    @objc private func geometryChanged(_ notification: Notification) {
        reposition()
    }

    @objc private func selectionChanged(_ notification: Notification) {
        // Synchronous, like scrolling: a drag-selection has to keep up with
        // PDFKit's own highlight on the rest of the line.
        selectionLines = nil
        reposition()
    }

    @objc private func documentChanged(_ notification: Notification) {
        // New page objects: nothing measured or drawn for the old ones applies,
        // and their identifiers may be reused by the new ones.
        generation += 1
        pageImages.removeAll()
        scanning.removeAll()
        bitmaps.removeAll()
        cacheBytes = 0
        rendering.removeAll()
        failed.removeAll()
        protectedKeys.removeAll()
        selectionLines = nil
        pageLayers.values.forEach { $0.removeFromSuperlayer() }
        pageLayers.removeAll()
        holdouts.removeAll()
        observeScrollView()
        reposition()
    }

    /// From the PDF view, after PDFKit lays out its pages or changes the box.
    func pageLayoutChanged() {
        reposition()
    }

    /// From the PDF view, whenever a page's markup is redrawn: find boxes,
    /// added or removed highlights, Reader Mode's annotation refresh. These
    /// come in loops over every affected page (a search touches every page
    /// with a match), so the stamp is updated at once and the layout pass is
    /// coalesced into one per run-loop turn, and only for a page on screen.
    func annotationsChanged(on page: PDFPage) {
        let pageID = ObjectIdentifier(page)
        guard let images = pageImages[pageID] else { return }
        // Only a change in the visible markup makes the bitmaps stale; find
        // boxes are drawn here as layers, not baked in.
        images.annotationStamp = Self.annotationStamp(of: page)
        guard pageLayers[pageID] != nil, !repositionQueued else { return }
        repositionQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.repositionQueued = false
            self.reposition()
        }
    }

    // MARK: Layout

    /// One picture as the current pass places it.
    private struct Placement {
        let key: ImageKey
        let page: PDFPage
        /// The part of the picture inside the displayed box, in page space.
        let rect: CGRect
        /// Whole device pixels in this view's coordinates.
        let snapped: CGRect
        var pixelSize: CGSize
    }

    /// Puts every held-out picture of every visible page where PDFKit is
    /// drawing that page right now. Synchronous by design (see the type).
    /// `rescale` is the settled pass that redraws bitmaps at a new size.
    func reposition(rescale: Bool = false) {
        #if DEBUG
        debugRepositionCount += 1
        #endif
        guard let pdfView, let window, superview != nil, pdfView.document != nil,
              let scrollView else {
            clearLayers()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        // The clip view, not the whole scroll view: legacy scroll bars sit
        // outside it and must stay uncovered.
        let clipFrame = convert(scrollView.contentView.frame, from: scrollView)
        contentLayer.frame = clipFrame
        let box = pdfView.displayBox
        let backing = window.backingScaleFactor
        let visible = pagesOnScreen(box: box)
        var placements = visible.flatMap { placements(on: $0, box: box, backing: backing) }

        // Never more on screen than the cache holds: past it, every picture is
        // drawn at a lower resolution rather than one evicting another forever.
        let fit = Self.fit(placements.map(\.pixelSize), budget: cacheBudget)
        if fit < 1 {
            for index in placements.indices { placements[index].pixelSize = Self.scaled(placements[index].pixelSize, fit) }
        }
        protectedKeys = Set(placements.map(\.key))

        var livePages = Set<ObjectIdentifier>()
        var liveKeys = Set<ImageKey>()
        var wantsRescale = false
        for placement in placements {
            let key = placement.key, page = placement.page
            guard let images = pageImages[key.page] else { continue }
            let rotation = Self.rotation(of: page)
            var current = bitmaps[key]
            if let bitmap = current, bitmap.rotation != rotation || bitmap.rect != placement.rect {
                // Drawn for another orientation or box: wrong content, not just
                // the wrong size.
                current = nil
            }
            if current == nil || current?.annotationStamp != images.annotationStamp {
                render(key, page: page, rect: placement.rect, pixelSize: placement.pixelSize, box: box)
            } else if let current, Self.differs(current.pixelSize, placement.pixelSize) {
                if rescale { render(key, page: page, rect: placement.rect, pixelSize: placement.pixelSize, box: box) }
                else { wantsRescale = true }
            }
            // Until a bitmap exists the inverted image shows, as it would
            // with the setting off; a stale one is better than that.
            guard let current else { continue }
            useClock += 1
            bitmaps[key]?.lastUse = useClock

            let pageRect = convert(pdfView.convert(page.bounds(for: box), from: page), from: pdfView)
                .offsetBy(dx: -clipFrame.minX, dy: -clipFrame.minY)
            let pageLayer = pageLayers[key.page] ?? makePageLayer(key.page)
            let holdout = holdouts[key] ?? makeHoldout(key, in: pageLayer)
            let origin = placement.snapped.origin
            let placed = placement.snapped
                .offsetBy(dx: -clipFrame.minX - pageRect.minX, dy: -clipFrame.minY - pageRect.minY)
            if livePages.insert(key.page).inserted { pageLayer.frame = pageRect }
            holdout.backing.frame = placed
            holdout.image.frame = holdout.backing.bounds
            if (holdout.image.contents as AnyObject?) !== current.image {
                holdout.image.contents = current.image
            }
            holdout.image.opacity = Float(brightness)
            placeSelection(selectionLines(on: page), on: page, imageRect: placement.rect, origin: origin,
                           in: holdout)
            placeFindBoxes((page as? ReaderPage)?.findHighlights ?? [], on: page, imageRect: placement.rect,
                           origin: origin, in: holdout, scale: pdfView.scaleFactor)
            liveKeys.insert(key)
        }

        for (pageID, layer) in pageLayers where !livePages.contains(pageID) {
            layer.removeFromSuperlayer()
            pageLayers[pageID] = nil
        }
        for (key, holdout) in holdouts where !liveKeys.contains(key) {
            holdout.backing.removeFromSuperlayer()
            holdouts[key] = nil
        }
        let shownBytes = placements.reduce(0) { $0 + Self.bytes(of: $1.pixelSize) }
        prepareNeighbours(of: visible, box: box, backing: backing, room: cacheBudget - shownBytes)
        if wantsRescale { scheduleRescale() }
    }

    /// The page's pictures that are held out and inside the displayed box,
    /// at the size they are on screen. Empty while the page is being scanned.
    private func placements(on page: PDFPage, box: PDFDisplayBox, backing: CGFloat) -> [Placement] {
        guard let pdfView, let images = images(on: page), !images.rects.isEmpty else { return [] }
        let shown = page.bounds(for: box)
        let crop = page.bounds(for: .cropBox)
        let pageID = ObjectIdentifier(page)
        var result: [Placement] = []
        for (index, picture) in images.rects.enumerated() where images.isPhotograph[index] != false {
            guard let rect = ImageHoldout.candidate(picture, shownIn: shown, pageArea: crop.width * crop.height)
            else { continue }
            let viewRect = convert(pdfView.convert(rect, from: page), from: pdfView)
            // Whole device pixels, grown outward: PDFKit's own edge pixels
            // blend the inverted image with the paper, and covering them
            // fully is what keeps a pale hairline from showing round the
            // photograph. The bitmap is the image alone, stretched by less
            // than a pixel to fill.
            let snapped = backingAlignedRect(viewRect, options: .alignAllEdgesOutward)
            result.append(Placement(key: ImageKey(page: pageID, index: index), page: page, rect: rect,
                                    snapped: snapped, pixelSize: Self.pixelSize(for: snapped.size, backing: backing)))
        }
        return result
    }

    /// The pages that intersect the view right now, worked out from the page
    /// geometry. `PDFView.visiblePages` is not used: right after `go(to:)` it
    /// was measured returning no pages during the very notifications this
    /// class follows, and caught up only later.
    private func pagesOnScreen(box: PDFDisplayBox) -> [PDFPage] {
        guard let pdfView, let document = pdfView.document, document.pageCount > 0 else { return [] }
        let shown = pdfView.bounds
        // The pages under two opposite corners bracket every page in between,
        // in any display mode; one page either side covers the page gaps.
        let corners = [NSPoint(x: shown.minX, y: shown.maxY), NSPoint(x: shown.maxX, y: shown.minY)]
        let indices = corners.compactMap { pdfView.page(for: $0, nearest: true) }.map(document.index(for:))
        guard let low = indices.min(), let high = indices.max() else { return [] }
        return (max(0, low - 1)...min(document.pageCount - 1, high + 1))
            .compactMap { document.page(at: $0) }
            .filter { pdfView.convert($0.bounds(for: box), from: $0).intersects(shown) }
    }

    private func clearLayers() {
        pageLayers.values.forEach { $0.removeFromSuperlayer() }
        pageLayers.removeAll()
        holdouts.removeAll()
    }

    private func makePageLayer(_ pageID: ObjectIdentifier) -> CALayer {
        let layer = CALayer()
        layer.masksToBounds = true
        contentLayer.addSublayer(layer)
        pageLayers[pageID] = layer
        return layer
    }

    private func makeHoldout(_ key: ImageKey, in pageLayer: CALayer) -> Holdout {
        let holdout = Holdout()
        pageLayer.addSublayer(holdout.backing)
        holdouts[key] = holdout
        return holdout
    }

    /// The overlay hides PDFKit's own find boxes where they cross a held-out
    /// picture, so it draws those parts itself: same box, same current-match
    /// outline, in the colour the filter gives them on the page.
    private func placeFindBoxes(_ boxes: [ReaderPage.Highlight], on page: PDFPage, imageRect: CGRect,
                                origin: CGPoint, in holdout: Holdout, scale: CGFloat) {
        let crossing = boxes.filter { $0.rect.intersects(imageRect) }
        resize(&holdout.findBoxes, to: crossing.count, in: holdout.backing, above: nil)
        for (layer, box) in zip(holdout.findBoxes, crossing) {
            layer.backgroundColor = findInk.copy(alpha: Self.matchBoxAlpha)
            layer.borderColor = findInk
            // Same 1 pt inset as `ReaderPage.draw`.
            layer.frame = frame(of: box.rect.insetBy(dx: 0, dy: 1), on: page, origin: origin)
            layer.borderWidth = box.isCurrent ? Self.currentMatchOutline * scale : 0
        }
    }

    /// PDFKit's selection highlight is hidden under a held-out picture too, so
    /// the parts of selected lines crossing it are drawn here, the way PDFKit
    /// draws them in light mode: the picture is shown as light mode shows it,
    /// so its selection is too (see `selectionInk`).
    private func placeSelection(_ lines: [CGRect], on page: PDFPage, imageRect: CGRect, origin: CGPoint,
                                in holdout: Holdout) {
        let crossing = lines.filter { $0.intersects(imageRect) }
        resize(&holdout.selectionBoxes, to: crossing.count, in: holdout.backing, above: holdout.image)
        let ink = Self.selectionInk(active: window?.isKeyWindow == true)
        for (layer, line) in zip(holdout.selectionBoxes, crossing) {
            layer.backgroundColor = ink
            layer.compositingFilter = Self.selectionBlend
            layer.frame = frame(of: line, on: page, origin: origin)
        }
    }

    /// PDFKit's selection colour as light mode shows it, laid over the page
    /// by multiplying, as PDFKit's own highlight measures on screen (see
    /// HANDOFF). In a key window it is the system's text selection colour in
    /// the light appearance; otherwise PDFKit dims the selection to grey.
    static func selectionInk(active: Bool) -> CGColor {
        guard active else { return inactiveSelectionInk }
        var ink = inactiveSelectionInk
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            ink = NSColor.selectedTextBackgroundColor.usingColorSpace(.sRGB)?.cgColor ?? ink
        }
        return ink
    }
    private static let inactiveSelectionInk = CGColor(srgbRed: 227 / 255, green: 227 / 255, blue: 227 / 255, alpha: 1)
    private static let selectionBlend: Any? = "multiplyBlendMode"

    private func resize(_ layers: inout [CALayer], to count: Int, in parent: CALayer, above sibling: CALayer?) {
        while layers.count > count { layers.removeLast().removeFromSuperlayer() }
        while layers.count < count {
            let layer = CALayer()
            if let anchor = layers.last ?? sibling { parent.insertSublayer(layer, above: anchor) }
            else { parent.addSublayer(layer) }
            layers.append(layer)
        }
    }

    /// A page-space rectangle in a holdout's backing coordinates.
    private func frame(of rect: CGRect, on page: PDFPage, origin: CGPoint) -> CGRect {
        guard let pdfView else { return .zero }
        return convert(pdfView.convert(rect, from: page), from: pdfView).offsetBy(dx: -origin.x, dy: -origin.y)
    }

    /// The selection's line rectangles on `page`, from a cache rebuilt once per
    /// selection change. Only pages showing a held-out picture ask, so a large
    /// selection costs one `selectionsByLine` per change, not one per frame.
    private func selectionLines(on page: PDFPage) -> [CGRect] {
        guard let selection = pdfView?.currentSelection, selection.pages.contains(page) else { return [] }
        if selectionLines == nil {
            var lines: [ObjectIdentifier: [CGRect]] = [:]
            for line in selection.selectionsByLine() {
                for linePage in line.pages {
                    lines[ObjectIdentifier(linePage), default: []].append(line.bounds(for: linePage))
                }
            }
            selectionLines = lines
        }
        return selectionLines?[ObjectIdentifier(page)] ?? []
    }

    private func scheduleRescale() {
        settleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reposition(rescale: true) }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay, execute: work)
    }

    /// The pages either side of the visible ones are scanned, classified and
    /// drawn ahead, so scrolling onto them does not show a negative first.
    /// Only when they fit in the cache beside what is on screen: otherwise
    /// they would push out bitmaps that are needed now.
    private func prepareNeighbours(of visible: [PDFPage], box: PDFDisplayBox, backing: CGFloat, room: Int) {
        guard let document = pdfView?.document,
              let first = visible.first.map(document.index(for:)),
              let last = visible.last.map(document.index(for:)) else { return }
        let neighbours = [first - 1, last + 1]
            .filter { $0 >= 0 && $0 < document.pageCount }
            .compactMap { document.page(at: $0) }
            .flatMap { placements(on: $0, box: box, backing: backing) }
        guard neighbours.reduce(0, { $0 + Self.bytes(of: $1.pixelSize) }) <= room else { return }
        for placement in neighbours {
            protectedKeys.insert(placement.key)
            guard let images = pageImages[placement.key.page] else { continue }
            if let bitmap = bitmaps[placement.key], bitmap.rotation == Self.rotation(of: placement.page),
               bitmap.rect == placement.rect, bitmap.annotationStamp == images.annotationStamp { continue }
            render(placement.key, page: placement.page, rect: placement.rect, pixelSize: placement.pixelSize,
                   box: box)
        }
    }

    // MARK: Finding and drawing

    /// The page's pictures, or nil while the content stream is still being
    /// scanned on the worker. Independent of the displayed box: placements
    /// apply the box, so Reader Mode and the rest share one scan.
    private func images(on page: PDFPage) -> PageImages? {
        let pageID = ObjectIdentifier(page)
        if let images = pageImages[pageID] { return images }
        guard !scanning.contains(pageID) else { return nil }
        guard let pageRef = page.pageRef else {
            pageImages[pageID] = PageImages(rects: [], annotationStamp: 0)
            return pageImages[pageID]
        }
        scanning.insert(pageID)
        let stamp = Self.annotationStamp(of: page)
        let generation = self.generation
        worker.async { [weak self] in
            let rects = ImageHoldout.pictureRects(in: pageRef)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation else { return }
                    self.scanning.remove(pageID)
                    self.pageImages[pageID] = PageImages(rects: rects, annotationStamp: stamp)
                    if !rects.isEmpty { self.reposition() }
                }
            }
        }
        return nil
    }

    /// Draws one picture on the worker, classifying it first if that has not
    /// been done. Markup annotations over the picture are drawn on top back on
    /// the main thread, because they are PDFKit objects.
    private func render(_ key: ImageKey, page: PDFPage, rect: CGRect, pixelSize: CGSize,
                        box: PDFDisplayBox) {
        let rotation = Self.rotation(of: page)
        let attempt = Attempt(pixelSize: pixelSize, rotation: rotation, rect: rect)
        guard !rendering.contains(key), failed[key] != attempt, let images = pageImages[key.page],
              let pageRef = page.pageRef else { return }
        rendering.insert(key)
        #if DEBUG
        debugRenderCount += 1
        #endif
        let transform = page.transform(for: box)
        let stamp = images.annotationStamp
        // A verdict belongs to the picture, not the fragment visible through
        // today's Reader Mode margins. Draw the holdout itself at the clipped size.
        let needsVerdict = images.isPhotograph[key.index] == nil
        let picture = images.rects[key.index].intersection(page.bounds(for: .cropBox))
        let classifier = RenderJob(pageRef: pageRef, transform: page.transform(for: .cropBox),
                                   rect: picture.isEmpty ? rect : picture)
        let annotations = page.displaysAnnotations
            ? page.annotations.filter { $0.shouldDisplay && $0.type != "Popup" && $0.bounds.intersects(rect) }
            : []
        let generation = self.generation
        let job = RenderJob(pageRef: pageRef, transform: transform, rect: rect)
        let side = Self.classifierSide
        #if DEBUG
        let fail = debugFailRenders
        #else
        let fail = false
        #endif

        worker.async { [weak self] in
            var verdict: Bool?
            if needsVerdict {
                let size = classifier.boxRect.size
                let sample = size.width > size.height
                    ? CGSize(width: side, height: max(1, (side * size.height / size.width).rounded()))
                    : CGSize(width: max(1, (side * size.width / size.height).rounded()), height: side)
                verdict = classifier.draw(pixelSize: sample)?.makeImage().map(ImageHoldout.looksLikePhotograph) ?? false
            }
            let context = verdict == false || fail ? nil : job.draw(pixelSize: pixelSize)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation else { return }
                    self.rendering.remove(key)
                    if let verdict { self.pageImages[key.page]?.isPhotograph[key.index] = verdict }
                    if let context {
                        // The context still has the page-to-bitmap transform.
                        for annotation in annotations { annotation.draw(with: box, in: context) }
                    }
                    if let image = context?.makeImage() {
                        self.store(Bitmap(image: image, pixelSize: pixelSize, rotation: rotation, rect: rect,
                                          annotationStamp: stamp, lastUse: self.useClock), for: key)
                    } else if verdict != false {
                        // Not retried for the same size, turn and box: asking
                        // again would fail again, on every layout pass.
                        self.failed[key] = attempt
                    }
                    self.reposition()
                }
            }
        }
    }

    /// Keeps the cache within budget by dropping the least recently used
    /// bitmaps that the last pass neither showed nor drew ahead.
    private func store(_ bitmap: Bitmap, for key: ImageKey) {
        if let old = bitmaps[key] { cacheBytes -= old.bytes }
        bitmaps[key] = bitmap
        cacheBytes += bitmap.bytes
        while cacheBytes > cacheBudget,
              let oldest = bitmaps.filter({ $0.key != key && !protectedKeys.contains($0.key) })
                  .min(by: { $0.value.lastUse < $1.value.lastUse }) {
            cacheBytes -= oldest.value.bytes
            bitmaps[oldest.key] = nil
        }
    }

    /// What the worker needs to draw one picture: CoreGraphics values only.
    private struct RenderJob: @unchecked Sendable {
        let pageRef: CGPDFPage
        /// Page space to the displayed box's space, rotation included
        /// (`PDFPage.transform(for:)`), so the bitmap comes out upright.
        let transform: CGAffineTransform
        /// The picture in page space.
        let rect: CGRect

        var boxRect: CGRect { rect.applying(transform).standardized }

        func draw(pixelSize: CGSize) -> CGContext? {
            let width = Int(pixelSize.width), height = Int(pixelSize.height)
            guard width > 0, height > 0, boxRect.width > 0, boxRect.height > 0,
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.scaleBy(x: CGFloat(width) / boxRect.width, y: CGFloat(height) / boxRect.height)
            context.translateBy(x: -boxRect.minX, y: -boxRect.minY)
            context.concatenate(transform)
            context.clip(to: rect)
            // PDFKit paints white paper under the content; a picture with
            // transparency shows it, exactly as in light mode.
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(rect)
            context.interpolationQuality = .high
            context.drawPDFPage(pageRef)
            return context
        }
    }

    // MARK: Small helpers

    private static func rotation(of page: PDFPage) -> Int {
        ((page.rotation % 360) + 360) % 360
    }

    private static func pixelSize(for size: CGSize, backing: CGFloat) -> CGSize {
        var width = (size.width * backing).rounded(), height = (size.height * backing).rounded()
        let longest = max(width, height)
        if longest > maximumBitmapSide {
            width = (width * maximumBitmapSide / longest).rounded()
            height = (height * maximumBitmapSide / longest).rounded()
        }
        return CGSize(width: max(1, width), height: max(1, height))
    }

    /// RGBA8, with room for the row padding CoreGraphics adds.
    private static func bytes(of size: CGSize) -> Int {
        (Int(size.width) * 4 + 63) / 64 * 64 * Int(size.height)
    }

    /// The scale that brings `sizes` together within `budget` bytes (1 when
    /// they already fit). A little under the exact root, for rounding.
    private static func fit(_ sizes: [CGSize], budget: Int) -> CGFloat {
        let needed = sizes.reduce(0) { $0 + bytes(of: $1) }
        guard needed > budget, needed > 0 else { return 1 }
        return (CGFloat(budget) / CGFloat(needed)).squareRoot() * 0.97
    }

    private static func scaled(_ size: CGSize, _ factor: CGFloat) -> CGSize {
        CGSize(width: max(1, (size.width * factor).rounded(.down)), height: max(1, (size.height * factor).rounded(.down)))
    }

    private static func differs(_ a: CGSize, _ b: CGSize) -> Bool {
        abs(a.width - b.width) > 0.05 * b.width || abs(a.height - b.height) > 0.05 * b.height
    }

    /// Identifies the page's visible markup, to tell when bitmaps are stale.
    private static func annotationStamp(of page: PDFPage) -> Int {
        var hasher = Hasher()
        for annotation in page.annotations where annotation.shouldDisplay {
            hasher.combine(ObjectIdentifier(annotation))
            hasher.combine(annotation.bounds.origin.x)
            hasher.combine(annotation.bounds.origin.y)
            hasher.combine(annotation.bounds.width)
            hasher.combine(annotation.bounds.height)
            hasher.combine(annotation.color.description)
            hasher.combine(annotation.type)
        }
        return hasher.finalize()
    }
}
