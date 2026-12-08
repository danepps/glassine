import CoreGraphics
import Foundation

/// Which pictures on a page keep their own colours in dark mode.
///
/// The Mac reader inverts the whole page with a layer filter, which turns
/// photographs into washed-out negatives. It cannot exempt a region inside a
/// filtered view, so it draws the original pixels of each held-out picture in
/// an unfiltered overlay on top (see HANDOFF, "Design decisions"). This file
/// is the platform-free half: finding where images are placed on a page, and
/// deciding from a small rendering whether a picture is a photograph (keep its
/// colours) or a chart, diagram or line art (let it invert with the page, since
/// a white-background figure would otherwise glare out of a dark page).
///
/// CoreGraphics only, so it can run on a worker thread against a `CGPDFPage`.
public enum ImageHoldout {

    // MARK: Thresholds

    /// Every tunable number in one place. The classifier ones were checked
    /// against the macOS desktop photographs and generated charts in
    /// `ImageHoldoutTests`; change them there and here together.
    public enum Threshold {
        /// Shorter than this on either side (in page points, after merging)
        /// is an icon, a bullet or a rule, not a picture worth keeping.
        public static let minimumSide: CGFloat = 24
        /// Larger than this fraction of the page is a scanned page or a
        /// full-bleed background: it inverts like text, as it always has.
        public static let maximumPageFraction: CGFloat = 0.6
        /// Placements this close (points) are one picture cut into strips or
        /// tiles, which many PDF producers do with photographs.
        public static let mergeTolerance: CGFloat = 1
        /// Two pictures are merged only if their union is at most this many
        /// times the area they cover: strips of one photograph fill their
        /// union, two photographs meeting at a corner do not.
        public static let maximumMergeSlack: CGFloat = 1.1
        /// Form XObjects nested deeper than this are not followed.
        public static let maximumFormDepth = 8
        /// A page that paints more forms or images than this is given up on
        /// and stays inverted: a form drawn ten times at each of eight levels
        /// would otherwise be a hundred million scans on one worker.
        public static let maximumFormScans = 2_000
        public static let maximumPlacements = 10_000

        /// The classifier looks at the picture shrunk to this many pixels on
        /// its long side, sampled nearest-neighbour so flat colours stay flat:
        /// smoothing would invent in-between shades along every edge of a
        /// chart, and those shades look like tonal range.
        public static let sampleSide = 64
        /// A pixel is near-white when every channel is above this (0...1).
        public static let nearWhiteChannel: Double = 0.92
        /// At least this share of near-white pixels reads as a figure on white
        /// paper (chart, diagram, line art, text) and stays inverted.
        public static let maximumNearWhiteFraction: Double = 0.5
        /// Colours are bucketed at 4 bits a channel. When the few most common
        /// buckets cover this much of the picture it is flat-colour artwork
        /// (a chart on any background, a diagram, a logo, a solid block) and
        /// stays inverted. Measured: generated charts and line art 0.96 to
        /// 1.0; flat-design wallpapers 0.80 to 0.91; the darkest desktop
        /// photographs at most 0.72.
        public static let paletteBuckets = 6
        public static let maximumPaletteCoverage: Double = 0.85
        /// Luminance is bucketed into this many levels (5 bits)...
        public static let luminanceLevels = 32
        /// ...a level counts as used when it holds more than this share...
        public static let levelMinimumFraction: Double = 0.005
        /// ...and a photograph uses more than this many. Kept low on purpose:
        /// night and low-key photographs use as few as 8 of the 32 levels,
        /// and the palette test above is what separates out charts.
        public static let minimumUsedLevels = 6
    }

    // MARK: Where images are

    /// Page-space rectangles of the pictures worth considering, in the
    /// page's own (unrotated) coordinates: image placements from the content
    /// stream, including those inside Form XObjects, without image masks and
    /// 1-bit images, merged where they tile one picture, and with icons, rules
    /// and page-sized scans removed. `pageBounds` is the visible box (crop box).
    public static func candidateRects(in page: CGPDFPage, pageBounds: CGRect) -> [CGRect] {
        candidateRects(from: imagePlacements(in: page), pageBounds: pageBounds)
    }

    /// The filtering and merging half of `candidateRects(in:pageBounds:)`.
    public static func candidateRects(from placements: [CGRect], pageBounds: CGRect) -> [CGRect] {
        pictures(from: placements).compactMap {
            candidate($0, shownIn: pageBounds, pageArea: pageBounds.width * pageBounds.height)
        }
    }

    /// The pictures on a page before any box is applied: placements merged
    /// where they tile one picture, in a stable order. The reader keeps these
    /// per page and applies `candidate(_:shownIn:pageArea:)` for whichever box
    /// it is showing, so switching boxes does not renumber the pictures.
    public static func pictureRects(in page: CGPDFPage) -> [CGRect] {
        pictures(from: imagePlacements(in: page))
    }

    private static func pictures(from placements: [CGRect]) -> [CGRect] {
        // Merge first: a photograph sliced into 4 pt strips is one picture,
        // and each strip alone would fail the minimum-side test.
        merged(placements, tolerance: Threshold.mergeTolerance)
            .sorted { ($0.maxY, -$0.minX) > ($1.maxY, -$1.minX) }
    }

    /// The part of a picture worth keeping inside the displayed box `shown`,
    /// or nil for an icon, a rule, or a scan covering more than
    /// `Threshold.maximumPageFraction` of `pageArea`. The area is the crop
    /// box's, whatever box is shown, so Reader Mode's tighter box does not
    /// change which pictures count.
    public static func candidate(_ picture: CGRect, shownIn shown: CGRect, pageArea: CGFloat) -> CGRect? {
        guard pageArea > 0,
              picture.width * picture.height <= Threshold.maximumPageFraction * pageArea else { return nil }
        let rect = picture.intersection(shown)
        guard !rect.isNull, min(rect.width, rect.height) >= Threshold.minimumSide else { return nil }
        return rect
    }

    /// Unions rectangles that overlap or come within `tolerance` of each
    /// other, repeatedly, so a chain of strips becomes one rectangle. Two
    /// rectangles join only when the union is about the area they cover
    /// (`Threshold.maximumMergeSlack`): otherwise the union would take in
    /// paper and text, as with two photographs meeting at a corner.
    public static func merged(_ rects: [CGRect], tolerance: CGFloat) -> [CGRect] {
        struct Piece { var rect: CGRect; var covered: CGFloat }
        func area(_ rect: CGRect) -> CGFloat { rect.width * rect.height }
        func joins(_ a: Piece, _ b: Piece) -> Bool {
            guard a.rect.insetBy(dx: -tolerance, dy: -tolerance).intersects(b.rect) else { return false }
            return area(a.rect.union(b.rect)) <= Threshold.maximumMergeSlack * (a.covered + b.covered)
        }
        var pending = rects.filter { !$0.isNull && !$0.isEmpty }.map { Piece(rect: $0, covered: area($0)) }
        var result: [Piece] = []
        while var current = pending.popLast() {
            var grew = true
            while grew {
                grew = false
                pending.removeAll { other in
                    guard joins(current, other) else { return false }
                    current = Piece(rect: current.rect.union(other.rect), covered: current.covered + other.covered)
                    grew = true
                    return true
                }
            }
            // A merged rectangle may now reach one already finished.
            if let index = result.firstIndex(where: { joins($0, current) }) {
                let done = result.remove(at: index)
                pending.append(Piece(rect: done.rect.union(current.rect), covered: done.covered + current.covered))
            } else {
                result.append(current)
            }
        }
        return result.map(\.rect)
    }

    /// Every image XObject placement on the page, in page space: the unit
    /// square through the current transformation matrix at each `Do`, cut
    /// down to the current clip (rectangular clips exactly, other clip paths
    /// by their bounding box) and to the enclosing forms' bounding boxes.
    /// Images placed with a skew or a rotation other than a multiple of 90
    /// degrees are left out, because their bounding box would include paper.
    /// Inline images (`BI`/`ID`/`EI`) are not seen. A page over the work
    /// limits (`Threshold.maximumFormScans`, `maximumPlacements`) gives none.
    public static func imagePlacements(in page: CGPDFPage) -> [CGRect] {
        guard let table = CGPDFOperatorTableCreate() else { return [] }
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            let scan = ScanState.from(info)
            scan.stack.append(scan.state)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            let scan = ScanState.from(info)
            if let top = scan.stack.popLast() { scan.state = top }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            let scan = ScanState.from(info)
            guard let v = ScanState.numbers(6, from: scanner) else { return }
            scan.state.ctm = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
                .concatenating(scan.state.ctm)
        }
        // Path construction, followed only for its bounding box, which is
        // what a clip (W, W*) made from it is taken to be.
        CGPDFOperatorTableSetCallback(table, "re") { scanner, info in
            guard let v = ScanState.numbers(4, from: scanner) else { return }
            ScanState.from(info).addToPath(CGRect(x: v[0], y: v[1], width: v[2], height: v[3]))
        }
        for (op, count) in [("m", 2), ("l", 2), ("c", 6), ("v", 4), ("y", 4)] {
            // A C callback cannot capture `count`, so each arity is its own closure.
            switch count {
            case 2:
                CGPDFOperatorTableSetCallback(table, op) { scanner, info in
                    guard let v = ScanState.numbers(2, from: scanner) else { return }
                    ScanState.from(info).addToPath(points: v)
                }
            case 4:
                CGPDFOperatorTableSetCallback(table, op) { scanner, info in
                    guard let v = ScanState.numbers(4, from: scanner) else { return }
                    ScanState.from(info).addToPath(points: v)
                }
            default:
                CGPDFOperatorTableSetCallback(table, op) { scanner, info in
                    guard let v = ScanState.numbers(6, from: scanner) else { return }
                    ScanState.from(info).addToPath(points: v)
                }
            }
        }
        CGPDFOperatorTableSetCallback(table, "W") { _, info in ScanState.from(info).clipPending = true }
        CGPDFOperatorTableSetCallback(table, "W*") { _, info in ScanState.from(info).clipPending = true }
        for op in ["n", "f", "F", "f*", "S", "s", "B", "B*", "b", "b*"] {
            CGPDFOperatorTableSetCallback(table, op) { _, info in ScanState.from(info).endPath() }
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            ScanState.from(info).paintXObject(scanner)
        }
        let state = ScanState(table: table)
        let stream = CGPDFContentStreamCreateWithPage(page)
        state.scan(stream)
        CGPDFContentStreamRelease(stream)
        return state.gaveUp ? [] : state.rects
    }

    /// Mutable state shared by the scanner callbacks, which are C function
    /// pointers and so cannot capture anything.
    private final class ScanState {
        /// The parts of the PDF graphics state that matter here.
        struct Graphics {
            var ctm = CGAffineTransform.identity
            /// Page space; `.infinite` until something clips.
            var clip = CGRect.infinite
        }

        let table: CGPDFOperatorTableRef
        var state = Graphics()
        var stack: [Graphics] = []
        /// Bounding box, in page space, of the path being built.
        var path = CGRect.null
        var clipPending = false
        var rects: [CGRect] = []
        /// Form streams being scanned right now, to break reference cycles.
        var activeForms: [CGPDFStreamRef] = []
        var formScans = 0
        var gaveUp = false

        init(table: CGPDFOperatorTableRef) { self.table = table }

        static func from(_ info: UnsafeMutableRawPointer?) -> ScanState {
            Unmanaged<ScanState>.fromOpaque(info!).takeUnretainedValue()
        }

        /// The operator's `count` numeric operands, in order.
        static func numbers(_ count: Int, from scanner: CGPDFScannerRef) -> [CGFloat]? {
            var v = [CGPDFReal](repeating: 0, count: count)
            for index in (0..<count).reversed() {
                guard CGPDFScannerPopNumber(scanner, &v[index]) else { return nil }
            }
            return v
        }

        func addToPath(_ rect: CGRect) {
            path = path.union(rect.applying(state.ctm))
        }

        /// Curve control points are included: they bound the curve.
        func addToPath(points v: [CGFloat]) {
            for index in stride(from: 0, to: v.count, by: 2) {
                let point = CGPoint(x: v[index], y: v[index + 1]).applying(state.ctm)
                path = path.union(CGRect(origin: point, size: .zero))
            }
        }

        /// A painting operator (or `n`) ends the path; a W or W* before it
        /// makes the path the new clip.
        func endPath() {
            if clipPending { state.clip = state.clip.intersection(path.isNull ? .zero : path) }
            clipPending = false
            path = .null
        }

        func scan(_ stream: CGPDFContentStreamRef) {
            let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(self).toOpaque())
            CGPDFScannerScan(scanner)
            CGPDFScannerRelease(scanner)
        }

        func paintXObject(_ scanner: CGPDFScannerRef) {
            guard !gaveUp else { return }
            var name: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &name), let name else { return }
            let content = CGPDFScannerGetContentStream(scanner)
            var stream: CGPDFStreamRef?
            guard let object = CGPDFContentStreamGetResource(content, "XObject", name),
                  CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let dictionary = CGPDFStreamGetDictionary(stream) else { return }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype else { return }
            switch String(cString: subtype) {
            case "Image":
                // Masks paint the current fill colour through a stencil and
                // 1-bit images are line art or scans: neither is a photograph.
                var isMask: CGPDFBoolean = 0
                if CGPDFDictionaryGetBoolean(dictionary, "ImageMask", &isMask), isMask != 0 { return }
                var bits: CGPDFInteger = 8
                if CGPDFDictionaryGetInteger(dictionary, "BitsPerComponent", &bits), bits == 1 { return }
                guard Self.isAxisAligned(state.ctm) else { return }
                let placed = CGRect(x: 0, y: 0, width: 1, height: 1).applying(state.ctm).standardized
                    .intersection(state.clip)
                guard !placed.isNull, !placed.isEmpty else { return }
                rects.append(placed)
                if rects.count > Threshold.maximumPlacements { gaveUp = true }
            case "Form":
                guard activeForms.count < Threshold.maximumFormDepth,
                      !activeForms.contains(stream) else { return }
                formScans += 1
                guard formScans <= Threshold.maximumFormScans else {
                    gaveUp = true
                    return
                }
                var matrix = CGAffineTransform.identity
                var array: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(dictionary, "Matrix", &array), let array,
                   CGPDFArrayGetCount(array) == 6 {
                    var v = [CGPDFReal](repeating: 0, count: 6)
                    for index in 0..<6 { _ = CGPDFArrayGetNumber(array, index, &v[index]) }
                    matrix = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
                }
                // A form without /Resources uses its parent's (an old PDF 1.1
                // allowance): its own dictionary has no XObject entry, so
                // lookups fall through to the parent stream.
                var resources: CGPDFDictionaryRef?
                if !CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources) {
                    resources = dictionary
                }
                guard let resources else { return }
                // A form runs inside an implicit q/Q, so whatever it does to
                // the state, the stack or the path is undone afterwards, even
                // when its own q and Q do not balance.
                let saved = (state, stack, path, clipPending)
                state.ctm = matrix.concatenating(state.ctm)
                if CGPDFDictionaryGetArray(dictionary, "BBox", &array), let array,
                   CGPDFArrayGetCount(array) == 4 {
                    var v = [CGPDFReal](repeating: 0, count: 4)
                    for index in 0..<4 { _ = CGPDFArrayGetNumber(array, index, &v[index]) }
                    let bbox = CGRect(x: min(v[0], v[2]), y: min(v[1], v[3]),
                                      width: abs(v[2] - v[0]), height: abs(v[3] - v[1]))
                    state.clip = state.clip.intersection(bbox.applying(state.ctm))
                }
                stack = []
                path = .null
                clipPending = false
                activeForms.append(stream)
                let formContent = CGPDFContentStreamCreateWithStream(stream, resources, content)
                scan(formContent)
                CGPDFContentStreamRelease(formContent)
                activeForms.removeLast()
                (state, stack, path, clipPending) = saved
            default:
                return
            }
        }

        /// A quarter-turn or no turn, no skew: the bounding box is the image.
        private static func isAxisAligned(_ m: CGAffineTransform) -> Bool {
            let epsilon: CGFloat = 1e-6
            let upright = abs(m.b) < epsilon && abs(m.c) < epsilon && abs(m.a) > epsilon && abs(m.d) > epsilon
            let quarter = abs(m.a) < epsilon && abs(m.d) < epsilon && abs(m.b) > epsilon && abs(m.c) > epsilon
            return upright || quarter
        }
    }

    // MARK: Photograph or figure

    /// Whether a rendering of the picture (as it looks on light paper) reads
    /// as a photograph. It is shrunk to `Threshold.sampleSide` first.
    public static func looksLikePhotograph(_ image: CGImage) -> Bool {
        let scale = min(1, CGFloat(Threshold.sampleSide) / CGFloat(max(image.width, image.height)))
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                          CGBitmapInfo.byteOrder32Big.rawValue),
              let data = context.data else { return false }
        // Transparent parts of the picture show the paper, which is white.
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self),
                                        count: width * height * 4)
        return looksLikePhotograph(rgba: bytes, pixelCount: width * height)
    }

    /// The decision itself, on opaque RGBA8 pixels in sRGB.
    public static func looksLikePhotograph(rgba: UnsafeBufferPointer<UInt8>, pixelCount: Int) -> Bool {
        guard pixelCount > 0, rgba.count >= pixelCount * 4 else { return false }
        let whiteFloor = UInt8(Threshold.nearWhiteChannel * 255)
        var nearWhite = 0
        var levels = [Int](repeating: 0, count: Threshold.luminanceLevels)
        var buckets = [Int](repeating: 0, count: 4096)
        for index in 0..<pixelCount {
            let r = rgba[index * 4], g = rgba[index * 4 + 1], b = rgba[index * 4 + 2]
            if r > whiteFloor && g > whiteFloor && b > whiteFloor { nearWhite += 1 }
            buckets[Int(r >> 4) << 8 | Int(g >> 4) << 4 | Int(b >> 4)] += 1
            // Rec. 709 luma on the encoded values: a histogram, not colour science.
            let luma = 0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)
            levels[min(Threshold.luminanceLevels - 1, Int(luma / 256 * Double(Threshold.luminanceLevels)))] += 1
        }
        let count = Double(pixelCount)
        guard Double(nearWhite) / count < Threshold.maximumNearWhiteFraction else { return false }
        let palette = buckets.sorted(by: >).prefix(Threshold.paletteBuckets).reduce(0, +)
        guard Double(palette) / count < Threshold.maximumPaletteCoverage else { return false }
        let used = levels.filter { Double($0) / count > Threshold.levelMinimumFraction }.count
        return used > Threshold.minimumUsedLevels
    }
}
