import CoreGraphics
import Foundation
import Testing
@testable import GlassineCore

/// The image finder and the photograph classifier behind Keep Image Colors.
/// The PDFs are written by hand (with a computed cross-reference table) so
/// each test controls exactly the operators, form matrices and image flags
/// the scanner has to deal with.
@Suite("Image holdout")
struct ImageHoldoutTests {

    // MARK: Fixtures

    /// One 612 x 792 page. `content` is the page's content stream; `xobjects`
    /// maps resource names to extra object bodies; `/Im1` (a 2 x 2 RGB image)
    /// is always available as object 4.
    private func page(content: String, xobjects: [String: String] = [:],
                      extraObjects: [String] = []) -> CGPDFPage {
        // Objects 1 catalog, 2 pages, 3 page, 4 Im1, 5 contents, then the
        // named XObjects in order, then any extra objects.
        let names = xobjects.keys.sorted()
        var resourceEntries = "/Im1 4 0 R"
        for (offset, name) in names.enumerated() { resourceEntries += " /\(name) \(6 + offset) 0 R" }
        var bodies = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 5 0 R " +
                "/Resources << /XObject << \(resourceEntries) >> >> >>",
            stream("/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB " +
                   "/BitsPerComponent 8 /Filter /ASCIIHexDecode", "FF0000 00FF00 0000FF FFFFFF>"),
            stream("", content)
        ]
        bodies += names.map { xobjects[$0]! }
        bodies += extraObjects
        var pdf = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, body) in bodies.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(body)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(bodies.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { pdf += String(format: "%010d 00000 n \n", offset) }
        pdf += "trailer\n<< /Size \(bodies.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        let document = CGPDFDocument(CGDataProvider(data: Data(pdf.utf8) as CFData)!)!
        return document.page(at: 1)!
    }

    private func stream(_ dictionary: String, _ data: String) -> String {
        "<< \(dictionary) /Length \(data.utf8.count) >>\nstream\n\(data)\nendstream"
    }

    private let letter = CGRect(x: 0, y: 0, width: 612, height: 792)

    // MARK: Finding images

    @Test("A plain image placement is its cm rectangle")
    func plainImage() {
        let rects = ImageHoldout.imagePlacements(in: page(content: "q 200 0 0 100 50 60 cm /Im1 Do Q"))
        #expect(rects == [CGRect(x: 50, y: 60, width: 200, height: 100)])
    }

    @Test("Nested cm operators concatenate, and Q restores")
    func cmChain() {
        let rects = ImageHoldout.imagePlacements(in: page(content:
            "q 2 0 0 2 10 10 cm q 100 0 0 50 5 5 cm /Im1 Do Q Q q 30 0 0 30 400 400 cm /Im1 Do Q"))
        #expect(rects == [CGRect(x: 20, y: 20, width: 200, height: 100),
                          CGRect(x: 400, y: 400, width: 30, height: 30)])
    }

    @Test("An image inside a Form XObject gets the form's Matrix and resources")
    func formXObject() {
        // The form names the image /Pic in its own resources; the page does
        // not know that name, so finding it proves the form's resources are used.
        let form = stream("/Type /XObject /Subtype /Form /BBox [0 0 500 500] " +
                          "/Matrix [1 0 0 1 100 200] /Resources << /XObject << /Pic 4 0 R >> >>",
                          "q 80 0 0 40 0 0 cm /Pic Do Q")
        let rects = ImageHoldout.imagePlacements(in: page(content: "q 1 0 0 1 10 10 cm /Fm1 Do Q",
                                                          xobjects: ["Fm1": form]))
        #expect(rects == [CGRect(x: 110, y: 210, width: 80, height: 40)])
    }

    @Test("A form that draws itself is followed only once")
    func formCycle() {
        let form = stream("/Type /XObject /Subtype /Form /BBox [0 0 500 500] " +
                          "/Resources << /XObject << /Fm1 6 0 R /Im1 4 0 R >> >>",
                          "q 50 0 0 50 0 0 cm /Im1 Do Q /Fm1 Do")
        let rects = ImageHoldout.imagePlacements(in: page(content: "/Fm1 Do", xobjects: ["Fm1": form]))
        #expect(rects == [CGRect(x: 0, y: 0, width: 50, height: 50)])
    }

    @Test("A rectangular clip cuts the placement down, and Q ends the clip")
    func clippedImage() {
        let rects = ImageHoldout.imagePlacements(in: page(content:
            "q 100 100 50 60 re W n 200 0 0 200 50 50 cm /Im1 Do Q q 30 0 0 30 400 400 cm /Im1 Do Q"))
        #expect(rects == [CGRect(x: 100, y: 100, width: 50, height: 60),
                          CGRect(x: 400, y: 400, width: 30, height: 30)])
    }

    @Test("A non-rectangular clip counts by its bounding box")
    func curvedClip() {
        let rects = ImageHoldout.imagePlacements(in: page(content:
            "q 100 100 m 200 100 l 150 180 l h W* n 300 0 0 300 0 0 cm /Im1 Do Q"))
        #expect(rects == [CGRect(x: 100, y: 100, width: 100, height: 80)])
    }

    @Test("An image inside a form is cut to the form's BBox")
    func formBBox() {
        let form = stream("/Type /XObject /Subtype /Form /BBox [0 0 50 30] " +
                          "/Matrix [1 0 0 1 100 200] /Resources << /XObject << /Pic 4 0 R >> >>",
                          "q 80 0 0 40 0 0 cm /Pic Do Q")
        let rects = ImageHoldout.imagePlacements(in: page(content: "/Fm1 Do", xobjects: ["Fm1": form]))
        #expect(rects == [CGRect(x: 100, y: 200, width: 50, height: 30)])
    }

    @Test("A form that pops more than it pushes cannot pop its parent's state")
    func unbalancedForm() {
        let form = stream("/Type /XObject /Subtype /Form /BBox [0 0 900 900]", "Q Q 5 0 0 5 0 0 cm")
        // Without the form, the Q would bring back the identity and the image
        // would land at 300,300, 100 wide.
        let rects = ImageHoldout.imagePlacements(in: page(
            content: "q 2 0 0 2 0 0 cm /Fm1 Do Q 100 0 0 100 300 300 cm /Im1 Do",
            xobjects: ["Fm1": form]))
        #expect(rects == [CGRect(x: 300, y: 300, width: 100, height: 100)])
    }

    @Test("A page that paints forms without end is given up, quickly")
    func formWorkLimit() {
        // F1 paints F2 ten times, F2 paints F3 ten times, ... F8 paints the
        // image: 10^7 image placements without a limit.
        var xobjects: [String: String] = [:]
        for level in 1...8 {
            let next = level < 8 ? "/F \(6 + level) 0 R" : "/F 4 0 R"
            let body = level < 8 ? String(repeating: "/F Do ", count: 10) : "q 50 0 0 50 0 0 cm /F Do Q"
            xobjects["F\(level)"] = stream("/Type /XObject /Subtype /Form /BBox [0 0 900 900] " +
                                           "/Resources << /XObject << \(next) >> >>", body)
        }
        let started = Date()
        let rects = ImageHoldout.imagePlacements(in: page(content: "/F1 Do", xobjects: xobjects))
        #expect(rects.isEmpty)
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test("Image masks, 1-bit images and skewed placements are not candidates")
    func excludedImages() {
        let mask = stream("/Type /XObject /Subtype /Image /Width 8 /Height 1 /ImageMask true " +
                          "/Filter /ASCIIHexDecode", "FF>")
        let bilevel = stream("/Type /XObject /Subtype /Image /Width 8 /Height 1 /ColorSpace /DeviceGray " +
                             "/BitsPerComponent 1 /Filter /ASCIIHexDecode", "0F>")
        let rects = ImageHoldout.imagePlacements(in: page(
            content: "q 100 0 0 100 0 0 cm /Mk Do Q q 100 0 0 100 200 0 cm /Bw Do Q " +
                "q 100 20 0 100 0 300 cm /Im1 Do Q q 0 100 -100 0 400 400 cm /Im1 Do Q",
            xobjects: ["Mk": mask, "Bw": bilevel]))
        // Only the quarter-turned placement survives; its box is exact.
        #expect(rects == [CGRect(x: 300, y: 400, width: 100, height: 100)])
    }

    @Test("A placement whose matrix overflows to infinity or NaN is not a candidate")
    func nonFinitePlacements() {
        // PDF has no exponent syntax and the scanner caps a long run of digits
        // well short of infinity, but a few cm operators multiply past it.
        let big = "1" + String(repeating: "0", count: 60) + ".0"         // 1e60
        let tiny = "0." + String(repeating: "0", count: 59) + "1"        // 1e-60
        let scaleUp = String(repeating: "\(big) 0 0 \(big) 0 0 cm ", count: 5)   // 1e300
        let contents = [
            // a = d = inf
            "q \(scaleUp)\(big) 0 0 \(big) 0 0 cm 100 0 0 100 0 0 cm /Im1 Do Q",
            // a and d finite (1e240), tx = inf
            "q \(scaleUp)\(tiny) 0 0 \(tiny) \(big) 0 cm 100 0 0 100 0 0 cm /Im1 Do Q",
            // inf x 0 = NaN in a and d
            "q \(scaleUp)\(big) 0 0 \(big) 0 0 cm 0 0 0 0 0 0 cm 100 0 0 100 0 0 cm /Im1 Do Q",
        ]
        for content in contents {
            let rects = ImageHoldout.imagePlacements(
                in: page(content: content + " q 30 0 0 30 400 400 cm /Im1 Do Q"))
            // The ordinary placement after it is still found.
            #expect(rects == [CGRect(x: 400, y: 400, width: 30, height: 30)], "\(content.prefix(60))")
        }
    }

    // MARK: Choosing candidates

    @Test("Strips that tile one photograph merge into one rectangle")
    func tiledStrips() {
        let strips = (0..<10).map { CGRect(x: 100, y: 300 + Double($0) * 10, width: 200, height: 10) }
        // Rounding in a producer's cm can leave a hairline gap or overlap.
        let nudged = strips.enumerated().map { $1.offsetBy(dx: 0, dy: $0 % 2 == 0 ? 0.4 : -0.3) }
        let rects = ImageHoldout.candidateRects(from: nudged, pageBounds: letter)
        #expect(rects.count == 1)
        let merged = try! #require(rects.first)
        #expect(abs(merged.minY - 300) < 0.5 && abs(merged.height - 100) < 1 && merged.width == 200)
    }

    @Test("Two photographs meeting at a corner or overlapping a little stay apart")
    func cornerPair() {
        let corner = ImageHoldout.merged([CGRect(x: 0, y: 0, width: 100, height: 100),
                                          CGRect(x: 100, y: 100, width: 100, height: 100)], tolerance: 1)
        #expect(corner.count == 2)
        let staggered = ImageHoldout.merged([CGRect(x: 0, y: 0, width: 100, height: 100),
                                             CGRect(x: 90, y: 60, width: 100, height: 100)], tolerance: 1)
        #expect(staggered.count == 2)
    }

    @Test("Merging chains through a rectangle found earlier")
    func mergeChains() {
        let rects = ImageHoldout.merged([CGRect(x: 0, y: 0, width: 10, height: 10),
                                         CGRect(x: 30, y: 0, width: 10, height: 10),
                                         CGRect(x: 10, y: 0, width: 20, height: 10)], tolerance: 1)
        #expect(rects == [CGRect(x: 0, y: 0, width: 40, height: 10)])
    }

    @Test("Icons, rules and page-sized scans are dropped; pictures are clipped to the page")
    func sizeLimits() {
        let rects = ImageHoldout.candidateRects(from: [
            CGRect(x: 10, y: 10, width: 16, height: 16),     // icon
            CGRect(x: 50, y: 700, width: 400, height: 2),    // rule
            CGRect(x: 300, y: 50, width: 200, height: 150),  // photograph
            CGRect(x: 500, y: 600, width: 200, height: 100)  // bleeds off the right edge
        ], pageBounds: letter)
        #expect(rects == [CGRect(x: 500, y: 600, width: 112, height: 100),
                          CGRect(x: 300, y: 50, width: 200, height: 150)])
        #expect(ImageHoldout.candidateRects(from: [letter], pageBounds: letter).isEmpty)
        #expect(ImageHoldout.candidateRects(from: [CGRect(x: 0, y: 0, width: 612, height: 480)],
                                            pageBounds: letter).isEmpty, "over 60% of the page")
    }

    @Test("Candidates from a real page: strips merge, a scan-sized image is left inverted")
    func candidatesFromPage() {
        var content = ""
        for strip in 0..<5 { content += "q 200 0 0 20 100 \(100 + strip * 20) cm /Im1 Do Q " }
        let strips = ImageHoldout.candidateRects(in: page(content: content), pageBounds: letter)
        #expect(strips == [CGRect(x: 100, y: 100, width: 200, height: 100)])
        let scan = ImageHoldout.candidateRects(in: page(content: "q 612 0 0 792 0 0 cm /Im1 Do Q"),
                                               pageBounds: letter)
        #expect(scan.isEmpty)
    }

    // MARK: Photograph or figure

    private func bitmap(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(context)
        return context.makeImage()!
    }

    private func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: 1)
    }

    @Test("A photograph-like image (gradient with noise) keeps its colours")
    func photoLike() {
        var generator = SystemRandomNumberGenerator()
        let image = bitmap(300, 200) { context in
            for y in stride(from: 0, to: 200, by: 2) {
                for x in stride(from: 0, to: 300, by: 2) {
                    let v = CGFloat(x + y) / 500 * 0.8 + CGFloat.random(in: 0...0.2, using: &generator)
                    context.setFillColor(rgb(v, v * 0.8, 1 - v))
                    context.fill(CGRect(x: x, y: y, width: 2, height: 2))
                }
            }
        }
        #expect(ImageHoldout.looksLikePhotograph(image))
    }

    @Test("A white-background bar chart stays inverted, and so does one on a dark background")
    func barCharts() {
        let palette = [rgb(0.2, 0.4, 0.8), rgb(0.9, 0.5, 0.1), rgb(0.3, 0.7, 0.3), rgb(0.8, 0.2, 0.2)]
        for background in [1.0, 0.15] {
            let image = bitmap(600, 400) { context in
                context.setFillColor(CGColor(gray: background, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
                for bar in 0..<10 {
                    context.setFillColor(palette[bar % palette.count])
                    context.fill(CGRect(x: 60 + bar * 52, y: 40, width: 36, height: 60 + (bar * 37) % 280))
                }
                context.setStrokeColor(CGColor(gray: 0.5, alpha: 1))
                context.setLineWidth(2)
                context.stroke(CGRect(x: 40, y: 40, width: 540, height: 340))
            }
            #expect(!ImageHoldout.looksLikePhotograph(image), "background \(background)")
        }
    }

    @Test("Black-on-white line art stays inverted")
    func lineArt() {
        let image = bitmap(600, 400) { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
            context.setStrokeColor(CGColor(gray: 0, alpha: 1))
            context.setLineWidth(3)
            for ring in 0..<12 {
                context.strokeEllipse(in: CGRect(x: 20 + ring * 40, y: 30 + ring * 10, width: 160, height: 120))
            }
        }
        #expect(!ImageHoldout.looksLikePhotograph(image))
    }

    @Test("A solid colour block is classed as artwork and stays inverted")
    func solidBlock() {
        let image = bitmap(200, 120) { context in
            context.setFillColor(rgb(0, 0, 1))
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 120))
        }
        #expect(!ImageHoldout.looksLikePhotograph(image))
    }
}
