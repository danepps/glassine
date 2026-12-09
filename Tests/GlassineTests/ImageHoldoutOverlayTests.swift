import AppKit
import GlassineCore
import PDFKit
import Testing
@testable import Glassine

extension MacAppTests {
    /// Keep Image Colors' overlay in a real (off-screen) window over a PDF
    /// with three photograph-like images, driving the run loop by hand.
    @Suite("Image holdout overlay", .serialized) @MainActor
    struct ImageHoldoutOverlayTests {

        /// A page with three noisy gradients, which the classifier keeps.
        private static func photoPDF() -> Data {
            let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
            let photo: CGImage = {
                let context = CGContext(data: nil, width: 300, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                var seed: UInt64 = 42
                for y in stride(from: 0, to: 100, by: 2) {
                    for x in stride(from: 0, to: 300, by: 2) {
                        seed = seed &* 6364136223846793005 &+ 1442695040888963407
                        let noise = CGFloat(seed >> 56) / 255 * 0.2
                        let v = CGFloat(x + y) / 400 * 0.8 + noise
                        context.setFillColor(CGColor(srgbRed: v, green: v * 0.8, blue: 1 - v, alpha: 1))
                        context.fill(CGRect(x: x, y: y, width: 2, height: 2))
                    }
                }
                return context.makeImage()!
            }()
            let output = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: 612, height: 792)
            let context = CGContext(consumer: CGDataConsumer(data: output)!, mediaBox: &box, nil)!
            context.beginPDFPage(nil)
            for row in 0..<3 {
                context.draw(photo, in: CGRect(x: 56, y: 80 + row * 230, width: 500, height: 170))
            }
            // One line of text lying across the middle photograph.
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            NSAttributedString(string: "Invented caption over the photograph",
                               attributes: [.font: NSFont.systemFont(ofSize: 18)])
                .draw(at: NSPoint(x: 120, y: 390))
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
            context.closePDF()
            return output as Data
        }

        private struct Rig {
            let window: NSWindow
            let pdfView: ReaderPDFView
            let overlay: ImageHoldoutOverlay
            var clipView: NSClipView { pdfView.subviews.compactMap { $0 as? NSScrollView }.first!.contentView }
        }

        private func makeRig(budget: Int? = nil, failRenders: Bool = false) -> Rig {
            _ = NSApplication.shared
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 900),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let container = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 900))
            window.contentView = container
            let pdfView = ReaderPDFView(frame: container.bounds)
            pdfView.autoresizingMask = [.width, .height]
            container.addSubview(pdfView)
            let overlay = ImageHoldoutOverlay(pdfView: pdfView)
            if let budget { overlay.cacheBudget = budget }
            overlay.debugFailRenders = failRenders
            container.addSubview(overlay, positioned: .above, relativeTo: pdfView)
            overlay.pinEdges(to: pdfView)
            pdfView.autoScales = true
            pdfView.document = PDFDocument(data: Self.photoPDF())
            container.layoutSubtreeIfNeeded()
            return Rig(window: window, pdfView: pdfView, overlay: overlay)
        }

        /// Runs the main run loop until `done` or the timeout.
        private func spin(_ seconds: Double, until done: () -> Bool = { false }) async {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end, !done() {
                try? await Task.sleep(for: .milliseconds(20))
            }
        }

        @Test func picturesAppearOnceTheirBitmapsExist() async {
            let rig = makeRig()
            defer { rig.window.close() }
            await spin(5) { rig.overlay.debugShownCount == 3 }
            #expect(rig.overlay.debugShownCount == 3)
        }

        /// More on screen than the cache holds: pictures are drawn smaller and
        /// rendering stops, rather than each new bitmap evicting a visible one.
        @Test func overBudgetRenderingSettles() async {
            let rig = makeRig(budget: 600_000)
            defer { rig.window.close() }
            await spin(5) { rig.overlay.debugShownCount == 3 }
            #expect(rig.overlay.debugShownCount == 3)
            await spin(0.6)  // past the zoom-settle delay
            let renders = rig.overlay.debugRenderCount
            await spin(1.5)
            #expect(rig.overlay.debugRenderCount == renders, "still rendering after settling")
            #expect(rig.overlay.debugCacheBytes <= 600_000)
        }

        /// A render that fails is not asked for again on every layout pass.
        @Test func failedRenderIsNotRetried() async {
            let rig = makeRig(failRenders: true)
            defer { rig.window.close() }
            await spin(2)
            let renders = rig.overlay.debugRenderCount
            #expect(renders == 3, "one attempt per picture")
            rig.overlay.reposition()
            await spin(1)
            #expect(rig.overlay.debugRenderCount == renders)
            #expect(rig.overlay.debugShownCount == 0)
        }

        /// The scroll observers are registered once however often the
        /// document is replaced (a Markdown file is re-rendered on every save).
        @Test func documentChangesDoNotStackScrollObservers() async {
            let rig = makeRig()
            defer { rig.window.close() }
            for _ in 0..<5 { rig.pdfView.document = PDFDocument(data: Self.photoPDF()) }
            await spin(0.5)
            let before = rig.overlay.debugRepositionCount
            NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: rig.clipView)
            #expect(rig.overlay.debugRepositionCount - before == 1)
        }

        /// A search touches every page with a match; the layout pass that
        /// follows is one per run-loop turn, not one per page.
        @Test func annotationChangesCoalesce() async throws {
            let rig = makeRig()
            defer { rig.window.close() }
            await spin(5) { rig.overlay.debugShownCount == 3 }
            let page = try #require(rig.pdfView.document?.page(at: 0))
            let before = rig.overlay.debugRepositionCount
            for _ in 0..<200 { rig.pdfView.annotationsChanged(on: page) }
            #expect(rig.overlay.debugRepositionCount == before)
            try await Task.sleep(for: .milliseconds(50))
            #expect(rig.overlay.debugRepositionCount - before == 1)
        }

        /// A selected line crossing a photograph is drawn over it, in the grey
        /// PDFKit uses outside a key window, and goes when the selection does.
        @Test func selectionIsDrawnOverPictures() async throws {
            let rig = makeRig()
            defer { rig.window.close() }
            await spin(5) { rig.overlay.debugShownCount == 3 }
            let page = try #require(rig.pdfView.document?.page(at: 0))
            rig.pdfView.setCurrentSelection(page.selection(for: NSRange(location: 0, length: 16)), animate: false)
            #expect(rig.overlay.debugSelectionBoxCount == 1, "drawn in the same turn as the selection")
            rig.pdfView.setCurrentSelection(nil, animate: false)
            #expect(rig.overlay.debugSelectionBoxCount == 0)
            let grey = ImageHoldoutOverlay.selectionInk(active: false).components!.prefix(3).map { Int(($0 * 255).rounded()) }
            #expect(grey == [227, 227, 227])
        }

        /// Find boxes over a photograph take the colour the page's filter gives
        /// the match ink, so a match across a photograph's edge is one colour.
        @Test func findInkFollowsPaperAndBrightness() throws {
            let name = "GlassineImageHoldoutInk.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: name))
            let previous = Prefs.defaults
            Prefs.defaults = defaults
            defer {
                Prefs.defaults = previous
                defaults.removePersistentDomain(forName: name)
            }
            func components(_ color: CGColor) -> [Int] { color.components!.prefix(3).map { Int(($0 * 255).rounded()) } }
            let black = ReaderViewController.screenColor(of: ReaderPage.matchInk,
                                                         through: ReaderViewController.makeDarkFilters())
            // The green measured through the filter on screen (see HANDOFF).
            for (got, want) in zip(components(black), [0x69, 0xE1, 0x70]) { #expect(abs(got - want) <= 4) }
            Prefs.darkPaper = .gray
            Prefs.darkModeBrightness = 0.6
            let dimmed = components(ReaderViewController.screenColor(of: ReaderPage.matchInk,
                                                                     through: ReaderViewController.makeDarkFilters()))
            #expect(dimmed[1] < components(black)[1] - 40, "brightness 60% dims the green")
        }
    }
}
