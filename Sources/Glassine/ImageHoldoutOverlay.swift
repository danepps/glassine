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

    /// Bitmaps kept for reuse, least recently used dropped first.
    private static let cacheBudget = 128 << 20
    private static let maximumBitmapSide: CGFloat = 4096
    /// The classifier gets a small rendering; it shrinks it further itself.
    private static let classifierSide: CGFloat = 128
    /// How long a zoom has to rest before images are redrawn for the new
    /// scale. Until then the previous bitmap is stretched, which is invisible
    /// while the zoom is moving and costs nothing.
    private static let settleDelay = 0.25
    /// The find-match green as it appears on screen after the inversion filter
    /// (`ReaderPage.matchInk`, measured through the filter: see HANDOFF). The
    /// overlay is outside the filter, so it paints the result directly.
    private static let matchScreenColor = CGColor(srgbRed: 0x69 / 255, green: 0xE1 / 255,
                                                  blue: 0x70 / 255, alpha: 1)
    private static let matchBoxAlpha: CGFloat = 0.35
    private static let currentMatchOutline: CGFloat = 1.5

    private weak var pdfView: ReaderPDFView?
    private weak var scrollView: NSScrollView?

    /// Dark Mode Brightness. The photograph is laid over black at this
    /// opacity, so it dims the way the page's own content does.
    var brightness: CGFloat = 1 {
        didSet { if brightness != oldValue { reposition() } }
    }

    private struct ImageKey: Hashable {
        let page: ObjectIdentifier
        let index: Int
    }

    /// What one page holds: candidate rectangles in page space, and for each
    /// the classifier's verdict once it has run. Decided once per image.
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
        let annotationStamp: Int
        var lastUse: Int
        var bytes: Int { image.bytesPerRow * image.height }
    }

    /// One held-out picture on screen: a black backing that clips, carrying
    /// the bitmap (at `brightness` opacity) and any find boxes crossing it.
    private final class Holdout {
        let backing = CALayer()
        let image = CALayer()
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
    /// Bumped whenever the document changes, so work started for the old
    /// pages is dropped when it comes back.
    private var generation = 0
    /// One worker per overlay, so one per document view. Only CoreGraphics
    /// runs here, on a `CGPDFPage` captured on the main thread: the pattern
    /// `ReaderContentBounds` uses, which keeps PDFKit itself on the main thread.
    private let worker = DispatchQueue(label: "com.epps.Glassine.image-holdout", qos: .userInitiated)

    /// One clipping layer per visible page, so nothing draws past a page edge.
    private var pageLayers: [ObjectIdentifier: CALayer] = [:]
    private var holdouts: [ImageKey: Holdout] = [:]
    private var settleWork: DispatchWorkItem?

    init(pdfView: ReaderPDFView) {
        self.pdfView = pdfView
        super.init(frame: pdfView.frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layerContentsRedrawPolicy = .never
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
        // A resting point after a gesture, a new screen or a new backing scale
        // gets one more full pass: a cheap guard against any change PDFKit
        // makes without a notification.
        center.addObserver(self, selector: follow,
                           name: NSWindow.didChangeBackingPropertiesNotification, object: window)
        center.addObserver(self, selector: follow, name: NSWindow.didChangeScreenNotification, object: window)
        observeScrollView()
    }

    /// PDFView scrolls with a private NSScrollView; its clip view's bounds
    /// change on every scroll and zoom step, before the frame is drawn.
    private func observeScrollView() {
        guard let pdfView, let scrollView = Self.scrollView(in: pdfView) else { return }
        let center = NotificationCenter.default
        if let old = self.scrollView, old !== scrollView {
            center.removeObserver(self, name: nil, object: old)
            center.removeObserver(self, name: nil, object: old.contentView)
            center.removeObserver(self, name: nil, object: old.documentView)
        }
        self.scrollView = scrollView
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

    @objc private func documentChanged(_ notification: Notification) {
        // New page objects: nothing measured or drawn for the old ones applies,
        // and their identifiers may be reused by the new ones.
        generation += 1
        pageImages.removeAll()
        scanning.removeAll()
        bitmaps.removeAll()
        cacheBytes = 0
        rendering.removeAll()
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
    /// added or removed highlights, Reader Mode's annotation refresh.
    func annotationsChanged(on page: PDFPage) {
        if let images = pageImages[ObjectIdentifier(page)] {
            // Only a change in the visible markup makes the bitmaps stale; find
            // boxes are drawn here as layers, not baked in.
            images.annotationStamp = Self.annotationStamp(of: page)
        }
        reposition()
    }

    // MARK: Layout

    /// Puts every held-out picture of every visible page where PDFKit is
    /// drawing that page right now. Synchronous by design (see the type).
    /// `rescale` is the settled pass that redraws bitmaps at a new size.
    func reposition(rescale: Bool = false) {
        guard let pdfView, let window, superview != nil, pdfView.document != nil else {
            clearLayers()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let box = pdfView.displayBox
        let backing = window.backingScaleFactor
        var livePages = Set<ObjectIdentifier>()
        var liveKeys = Set<ImageKey>()
        var wantsRescale = false
        let visible = pagesOnScreen(box: box)

        for page in visible {
            let pageID = ObjectIdentifier(page)
            guard let images = images(on: page), !images.rects.isEmpty else { continue }
            let pageRect = convert(pdfView.convert(page.bounds(for: box), from: page), from: pdfView)
            let pageLayer = pageLayers[pageID] ?? makePageLayer(pageID)
            pageLayer.frame = pageRect
            livePages.insert(pageID)
            let rotation = Self.rotation(of: page)
            let findBoxes = (page as? ReaderPage)?.findHighlights ?? []

            for (index, rect) in images.rects.enumerated() where images.isPhotograph[index] != false {
                let key = ImageKey(page: pageID, index: index)
                let viewRect = convert(pdfView.convert(rect, from: page), from: pdfView)
                // Whole device pixels, grown outward: PDFKit's own edge pixels
                // blend the inverted image with the paper, and covering them
                // fully is what keeps a pale hairline from showing round the
                // photograph. The bitmap is the image alone, stretched by less
                // than a pixel to fill.
                let snapped = backingAlignedRect(viewRect, options: .alignAllEdgesOutward)
                let wanted = Self.pixelSize(for: snapped.size, backing: backing)
                let current = bitmaps[key].flatMap { $0.rotation == rotation ? $0 : nil }
                if current == nil || current?.annotationStamp != images.annotationStamp {
                    render(key, page: page, rect: rect, pixelSize: wanted, box: box)
                } else if let current, Self.differs(current.pixelSize, wanted) {
                    if rescale { render(key, page: page, rect: rect, pixelSize: wanted, box: box) }
                    else { wantsRescale = true }
                }
                // Until a bitmap exists the inverted image shows, as it would
                // with the setting off; a stale one is better than that.
                guard let current else { continue }
                useClock += 1
                bitmaps[key]?.lastUse = useClock

                let holdout = holdouts[key] ?? makeHoldout(key, in: pageLayer)
                holdout.backing.frame = snapped.offsetBy(dx: -pageRect.minX, dy: -pageRect.minY)
                holdout.image.frame = holdout.backing.bounds
                if (holdout.image.contents as AnyObject?) !== current.image {
                    holdout.image.contents = current.image
                }
                holdout.image.opacity = Float(brightness)
                placeFindBoxes(findBoxes, on: page, imageRect: rect, origin: snapped.origin,
                               in: holdout, scale: pdfView.scaleFactor)
                liveKeys.insert(key)
            }
        }

        for (pageID, layer) in pageLayers where !livePages.contains(pageID) {
            layer.removeFromSuperlayer()
            pageLayers[pageID] = nil
        }
        for (key, holdout) in holdouts where !liveKeys.contains(key) {
            holdout.backing.removeFromSuperlayer()
            holdouts[key] = nil
        }
        prepareNeighbours(of: visible, box: box, backing: backing)
        if wantsRescale { scheduleRescale() }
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
        self.layer?.addSublayer(layer)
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
    /// outline, in the colours the filter would have produced.
    private func placeFindBoxes(_ boxes: [ReaderPage.Highlight], on page: PDFPage, imageRect: CGRect,
                                origin: CGPoint, in holdout: Holdout, scale: CGFloat) {
        guard let pdfView else { return }
        let crossing = boxes.filter { $0.rect.intersects(imageRect) }
        while holdout.findBoxes.count > crossing.count { holdout.findBoxes.removeLast().removeFromSuperlayer() }
        while holdout.findBoxes.count < crossing.count {
            let layer = CALayer()
            layer.backgroundColor = Self.matchScreenColor.copy(alpha: Self.matchBoxAlpha)
            layer.borderColor = Self.matchScreenColor
            holdout.backing.addSublayer(layer)
            holdout.findBoxes.append(layer)
        }
        for (layer, box) in zip(holdout.findBoxes, crossing) {
            // Same 1 pt inset as `ReaderPage.draw`.
            let inView = convert(pdfView.convert(box.rect.insetBy(dx: 0, dy: 1), from: page), from: pdfView)
            layer.frame = inView.offsetBy(dx: -origin.x, dy: -origin.y)
            layer.borderWidth = box.isCurrent ? Self.currentMatchOutline * scale : 0
        }
    }

    private func scheduleRescale() {
        settleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reposition(rescale: true) }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay, execute: work)
    }

    /// The pages either side of the visible ones are scanned, classified and
    /// drawn ahead, so scrolling onto them does not show a negative first.
    private func prepareNeighbours(of visible: [PDFPage], box: PDFDisplayBox, backing: CGFloat) {
        guard let pdfView, let document = pdfView.document,
              let first = visible.first.map(document.index(for:)),
              let last = visible.last.map(document.index(for:)) else { return }
        for index in [first - 1, last + 1] where index >= 0 && index < document.pageCount {
            guard let page = document.page(at: index), let images = images(on: page) else { continue }
            let rotation = Self.rotation(of: page)
            for (imageIndex, rect) in images.rects.enumerated() where images.isPhotograph[imageIndex] != false {
                let key = ImageKey(page: ObjectIdentifier(page), index: imageIndex)
                if let bitmap = bitmaps[key], bitmap.rotation == rotation,
                   bitmap.annotationStamp == images.annotationStamp { continue }
                let size = convert(pdfView.convert(rect, from: page), from: pdfView).size
                render(key, page: page, rect: rect, pixelSize: Self.pixelSize(for: size, backing: backing),
                       box: box)
            }
        }
    }

    // MARK: Finding and drawing

    /// The page's candidates, or nil while the content stream is still being
    /// scanned on the worker.
    private func images(on page: PDFPage) -> PageImages? {
        let pageID = ObjectIdentifier(page)
        if let images = pageImages[pageID] { return images }
        guard !scanning.contains(pageID) else { return nil }
        guard let pageRef = page.pageRef else {
            pageImages[pageID] = PageImages(rects: [], annotationStamp: 0)
            return pageImages[pageID]
        }
        scanning.insert(pageID)
        let crop = page.bounds(for: .cropBox)
        let stamp = Self.annotationStamp(of: page)
        let generation = self.generation
        worker.async { [weak self] in
            let rects = ImageHoldout.candidateRects(in: pageRef, pageBounds: crop)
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
        guard !rendering.contains(key), let images = pageImages[key.page],
              let pageRef = page.pageRef else { return }
        rendering.insert(key)
        let transform = page.transform(for: box)
        let rotation = Self.rotation(of: page)
        let stamp = images.annotationStamp
        let needsVerdict = images.isPhotograph[key.index] == nil
        let annotations = page.displaysAnnotations
            ? page.annotations.filter { $0.shouldDisplay && $0.type != "Popup" && $0.bounds.intersects(rect) }
            : []
        let generation = self.generation
        let job = RenderJob(pageRef: pageRef, transform: transform, rect: rect)
        let side = Self.classifierSide

        worker.async { [weak self] in
            var verdict: Bool?
            if needsVerdict {
                let sample = job.boxRect.width > job.boxRect.height
                    ? CGSize(width: side, height: max(1, (side * job.boxRect.height / job.boxRect.width).rounded()))
                    : CGSize(width: max(1, (side * job.boxRect.width / job.boxRect.height).rounded()), height: side)
                verdict = job.draw(pixelSize: sample)?.makeImage().map(ImageHoldout.looksLikePhotograph) ?? false
            }
            let context = verdict == false ? nil : job.draw(pixelSize: pixelSize)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation else { return }
                    self.rendering.remove(key)
                    if let verdict { self.pageImages[key.page]?.isPhotograph[key.index] = verdict }
                    guard let context else {
                        self.reposition()
                        return
                    }
                    if !annotations.isEmpty {
                        // The context still has the page-to-bitmap transform.
                        for annotation in annotations { annotation.draw(with: box, in: context) }
                    }
                    guard let image = context.makeImage() else { return }
                    self.store(Bitmap(image: image, pixelSize: pixelSize, rotation: rotation,
                                      annotationStamp: stamp, lastUse: self.useClock), for: key)
                    self.reposition()
                }
            }
        }
    }

    private func store(_ bitmap: Bitmap, for key: ImageKey) {
        if let old = bitmaps[key] { cacheBytes -= old.bytes }
        bitmaps[key] = bitmap
        cacheBytes += bitmap.bytes
        while cacheBytes > Self.cacheBudget, bitmaps.count > 1,
              let oldest = bitmaps.min(by: { $0.value.lastUse < $1.value.lastUse }) {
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
