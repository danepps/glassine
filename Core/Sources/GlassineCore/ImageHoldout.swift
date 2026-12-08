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
        /// Form XObjects nested deeper than this are not followed.
        public static let maximumFormDepth = 8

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
        let pageArea = pageBounds.width * pageBounds.height
        guard pageArea > 0 else { return [] }
        // Merge first: a photograph sliced into 4 pt strips is one picture,
        // and each strip alone would fail the minimum-side test.
        return merged(placements, tolerance: Threshold.mergeTolerance)
            .map { $0.intersection(pageBounds) }
            .filter { rect in
                !rect.isNull
                    && min(rect.width, rect.height) >= Threshold.minimumSide
                    && rect.width * rect.height <= Threshold.maximumPageFraction * pageArea
            }
            .sorted { ($0.maxY, -$0.minX) > ($1.maxY, -$1.minX) }
    }

    /// Unions rectangles that overlap or come within `tolerance` of each
    /// other, repeatedly, so a chain of strips becomes one rectangle.
    public static func merged(_ rects: [CGRect], tolerance: CGFloat) -> [CGRect] {
        var pending = rects.filter { !$0.isNull && !$0.isEmpty }
        var result: [CGRect] = []
        while var current = pending.popLast() {
            var grew = true
            while grew {
                grew = false
                let reach = current.insetBy(dx: -tolerance, dy: -tolerance)
                pending.removeAll { other in
                    guard reach.intersects(other) else { return false }
                    current = current.union(other)
                    grew = true
                    return true
                }
            }
            // A merged rectangle may now reach one already finished.
            if let index = result.firstIndex(where: {
                $0.insetBy(dx: -tolerance, dy: -tolerance).intersects(current)
            }) {
                pending.append(result.remove(at: index).union(current))
            } else {
                result.append(current)
            }
        }
        return result
    }

    /// Every image XObject placement on the page, in page space: the unit
    /// square through the current transformation matrix at each `Do`. Images
    /// placed with a skew or a rotation other than a multiple of 90 degrees
    /// are left out, because their bounding box would include paper. Inline
    /// images (`BI`/`ID`/`EI`) are not seen.
    public static func imagePlacements(in page: CGPDFPage) -> [CGRect] {
        guard let table = CGPDFOperatorTableCreate() else { return [] }
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            let scan = ScanState.from(info)
            scan.stack.append(scan.ctm)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            let scan = ScanState.from(info)
            if let top = scan.stack.popLast() { scan.ctm = top }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            let scan = ScanState.from(info)
            var v = [CGPDFReal](repeating: 0, count: 6)
            for index in (0..<6).reversed() {
                guard CGPDFScannerPopNumber(scanner, &v[index]) else { return }
            }
            scan.ctm = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
                .concatenating(scan.ctm)
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            ScanState.from(info).paintXObject(scanner)
        }
        let state = ScanState(table: table)
        let stream = CGPDFContentStreamCreateWithPage(page)
        state.scan(stream)
        CGPDFContentStreamRelease(stream)
        return state.rects
    }

    /// Mutable state shared by the scanner callbacks, which are C function
    /// pointers and so cannot capture anything.
    private final class ScanState {
        let table: CGPDFOperatorTableRef
        var ctm = CGAffineTransform.identity
        var stack: [CGAffineTransform] = []
        var rects: [CGRect] = []
        /// Form streams being scanned right now, to break reference cycles.
        var activeForms: [CGPDFStreamRef] = []

        init(table: CGPDFOperatorTableRef) { self.table = table }

        static func from(_ info: UnsafeMutableRawPointer?) -> ScanState {
            Unmanaged<ScanState>.fromOpaque(info!).takeUnretainedValue()
        }

        func scan(_ stream: CGPDFContentStreamRef) {
            let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(self).toOpaque())
            CGPDFScannerScan(scanner)
            CGPDFScannerRelease(scanner)
        }

        func paintXObject(_ scanner: CGPDFScannerRef) {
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
                guard Self.isAxisAligned(ctm) else { return }
                rects.append(CGRect(x: 0, y: 0, width: 1, height: 1).applying(ctm).standardized)
            case "Form":
                guard activeForms.count < Threshold.maximumFormDepth,
                      !activeForms.contains(stream) else { return }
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
                let savedCTM = ctm, savedDepth = stack.count
                ctm = matrix.concatenating(ctm)
                activeForms.append(stream)
                let formContent = CGPDFContentStreamCreateWithStream(stream, resources, content)
                scan(formContent)
                CGPDFContentStreamRelease(formContent)
                activeForms.removeLast()
                ctm = savedCTM
                stack.removeLast(max(0, stack.count - savedDepth))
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
