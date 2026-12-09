import AppKit
import GlassineCore
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import Glassine

extension MacAppTests {
    @Suite("Go to Page labels") @MainActor
    struct PageLabelTests {

        /// A blank PDF of `pages` pages with the given /PageLabels ranges, e.g.
        /// "0 << /S /r >> 2 << /S /D /P (A-) >>" for i, ii, A-1, A-2. Written by
        /// hand because CoreGraphics cannot write /PageLabels; PDFKit rebuilds
        /// the xref, so the offsets only need to be close.
        private func labelledData(pageLabels: String?, pages: Int = 4) -> Data {
            let kids = (0..<pages).map { "\($0 + 3) 0 R" }.joined(separator: " ")
            var objects = ["<< /Type /Catalog /Pages 2 0 R"
                           + (pageLabels.map { " /PageLabels << /Nums [\($0)] >>" } ?? "") + " >>",
                           "<< /Type /Pages /Count \(pages) /Kids [\(kids)] >>"]
            for _ in 0..<pages {
                objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] >>")
            }
            var text = "%PDF-1.4\n"
            var offsets: [Int] = []
            for (number, body) in objects.enumerated() {
                offsets.append(text.utf8.count)
                text += "\(number + 1) 0 obj\n\(body)\nendobj\n"
            }
            let xref = text.utf8.count
            text += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
            for offset in offsets { text += String(format: "%010d 00000 n \n", offset) }
            text += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
            return Data(text.utf8)
        }

        private func labelledDocument(pageLabels: String?, pages: Int = 4) throws -> PDFDocument {
            try #require(PDFDocument(data: labelledData(pageLabels: pageLabels, pages: pages)))
        }

        /// The fixture opened in a real reader window (never shown), with an
        /// isolated defaults store so no reading position is saved or restored.
        private func withReader(
            _ data: Data,
            _ body: (ReaderWindowController, PDFView, PDFDocument) throws -> Void
        ) throws {
            _ = NSApplication.shared
            Prefs.flushRecentDocumentWrites()
            let name = "com.epps.Glassine.page-label-tests.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: name))
            let previous = Prefs.defaults
            Prefs.defaults = defaults
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("GlassinePageLabels-\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer {
                Prefs.flushRecentDocumentWrites()
                Prefs.defaults = previous
                defaults.removePersistentDomain(forName: name)
                try? FileManager.default.removeItem(at: folder)
            }
            let url = folder.appendingPathComponent("Sample.pdf")
            try data.write(to: url)
            let document = try GlassineDocument(contentsOf: url, ofType: UTType.pdf.identifier)
            document.makeWindowControllers()
            defer { document.close() }
            let controller = try #require(document.windowControllers.first as? ReaderWindowController)
            let window = try #require(controller.window)
            let split = try #require(window.contentViewController?.children.first as? NSSplitViewController)
            let reader = try #require(split.splitViewItems.last?.viewController as? ReaderViewController)
            let pdf = try #require(document.pdf)
            try body(controller, reader.pdfView, pdf)
        }

        /// Go to each page in turn and collect what the reader shows there.
        private func readouts(_ controller: ReaderWindowController, _ pdfView: PDFView,
                              _ pdf: PDFDocument) throws -> [(text: String, prefill: String?)] {
            try (0..<pdf.pageCount).map { index in
                pdfView.go(to: try #require(pdf.page(at: index)))
                try #require(pdfView.currentPage === pdf.page(at: index))
                return (controller.pageIndicatorReadout.text, controller.pageFieldPrefill)
            }
        }

        @Test("The indicator leads with a page's own label and keeps its place after it")
        func indicatorShowsLabels() throws {
            let data = labelledData(pageLabels: "0 << /S /r >> 2 << /S /D /P (A-) >> 4 << /S /D >>",
                                    pages: 6)
            try withReader(data) { controller, pdfView, pdf in
                #expect(ReaderWindowController.pageLabelsMayDiffer(in: pdf))
                let shown = try readouts(controller, pdfView, pdf)
                #expect(shown.map(\.text) == ["i (1 of 6)", "ii (2 of 6)", "A-1 (3 of 6)",
                                              "A-2 (4 of 6)", "1 (5 of 6)", "2 (6 of 6)"])
                // Every label here leads back to its page, the body's "1" and
                // "2" included: an exact label beats the physical number.
                #expect(shown.map(\.prefill) == ["i", "ii", "A-1", "A-2", "1", "2"])
                for (index, readout) in shown.enumerated() {
                    let prefill = try #require(readout.prefill)
                    #expect(controller.pageTarget(for: prefill, in: pdf) == index)
                }
                #expect(controller.pageIndicatorReadout.toolTip == "Go to page (\u{2325}\u{2318}G)")
            }
        }

        @Test("Without labels of its own a document reads and sizes exactly as before")
        func indicatorWithoutLabels() throws {
            var widths: [CGFloat] = []
            for ranges in [nil, "0 << /S /D >>"] {
                try withReader(labelledData(pageLabels: ranges)) { controller, pdfView, pdf in
                    #expect(!ReaderWindowController.pageLabelsMayDiffer(in: pdf))
                    let shown = try readouts(controller, pdfView, pdf)
                    #expect(shown.map(\.text) == (1...4).map { "Page \($0) of 4" })
                    #expect(shown.map(\.prefill) == (1...4).map { "\($0)" })
                    widths.append(controller.pageIndicatorWidthForCurrentDocument)
                }
            }
            let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            let today = ceil("Page 4 of 4".size(withAttributes: [.font: font]).width) + 20
            #expect(widths == [today, today])
            try withReader(labelledData(pageLabels: "0 << /S /r >>")) { controller, _, _ in
                #expect(controller.pageIndicatorWidthForCurrentDocument > today)
            }
        }

        @Test("A repeated label opens Go to Page with the number, which stays put")
        func repeatedLabels() throws {
            let data = labelledData(pageLabels: "0 << /S /D /P (A-) >> 2 << /S /D /P (A-) >>")
            try withReader(data) { controller, pdfView, pdf in
                let shown = try readouts(controller, pdfView, pdf)
                #expect(shown.map(\.text) == ["A-1 (1 of 4)", "A-2 (2 of 4)",
                                              "A-1 (3 of 4)", "A-2 (4 of 4)"])
                #expect(shown.map(\.prefill) == ["A-1", "A-2", "3", "4"])
                for (index, readout) in shown.enumerated() {
                    #expect(controller.pageTarget(for: try #require(readout.prefill), in: pdf) == index)
                }
            }
        }

        @Test("Committing the field unchanged stays put, even when its number is another page's label")
        func unchangedPrefillStays() throws {
            // Labelled 3, A, A: physical page 3 repeats an earlier label, so it
            // opens with "3", which as typed text is the first page's label.
            let data = labelledData(pageLabels: "0 << /P (3) >> 1 << /P (A) >>", pages: 3)
            try withReader(data) { controller, pdfView, pdf in
                let shown = try readouts(controller, pdfView, pdf)
                #expect(shown.map(\.text) == ["3 (1 of 3)", "A (2 of 3)", "A (3 of 3)"])
                #expect(shown.map(\.prefill) == ["3", "A", "3"])
                #expect(controller.pageTarget(for: "3", in: pdf) == 0)
                controller.beginPageEdit()
                #expect(controller.pageCommitTarget(for: "3", in: pdf) == 2)
                #expect(controller.pageCommitTarget(for: "A", in: pdf) == 1)
                // Typed afresh on another page, "3" is the label again.
                pdfView.go(to: try #require(pdf.page(at: 1)))
                #expect(controller.pageCommitTarget(for: "3", in: pdf) == 0)
            }
        }

        @Test("A long label is shortened in the middle to fit; the tooltip and field keep it whole")
        func longLabel() throws {
            let full = "Supplementary Appendix Table S-1"
            let data = labelledData(pageLabels: "0 << /S /D /P (Supplementary Appendix Table S-) >>")
            try withReader(data) { controller, pdfView, pdf in
                let width = controller.pageIndicatorWidthForCurrentDocument
                let shown = try readouts(controller, pdfView, pdf)
                pdfView.go(to: try #require(pdf.page(at: 0)))
                let readout = controller.pageIndicatorReadout
                #expect(readout.text.contains("\u{2026}"))
                #expect(readout.text.hasPrefix("S") && readout.text.hasSuffix("1 (1 of 4)"), "\(readout.text)")
                let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
                #expect(readout.text.size(withAttributes: [.font: font]).width <= width - 19)
                #expect(readout.toolTip?.hasPrefix("\(full) (1 of 4)\n") == true)
                #expect(shown[0].prefill == full)
                #expect(controller.pageTarget(for: full, in: pdf) == 0)
                // Paging does not move the capsule.
                #expect(controller.pageIndicatorWidthForCurrentDocument == width)
            }
        }

        @Test("A locked document shows its labels once it is unlocked")
        func lockedDocument() throws {
            let source = try labelledDocument(pageLabels: "0 << /S /r >> 2 << /S /D /P (A-) >>")
            let options: [PDFDocumentWriteOption: Any] = [
                .ownerPasswordOption: "owner", .userPasswordOption: "reader"
            ]
            let encrypted = try #require(source.dataRepresentation(options: options))
            try withReader(encrypted) { controller, pdfView, pdf in
                try #require(pdf.isLocked)
                try #require(pdf.unlock(withPassword: "reader"))
                pdfView.go(to: try #require(pdf.page(at: 1)))
                #expect(controller.pageIndicatorReadout.text == "ii (2 of 4)")
                #expect(controller.pageFieldPrefill == "ii")
                pdfView.go(to: try #require(pdf.page(at: 2)))
                #expect(controller.pageIndicatorReadout.text == "A-1 (3 of 4)")
                let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
                let unlabelled = ceil("Page 4 of 4".size(withAttributes: [.font: font]).width) + 20
                #expect(controller.pageIndicatorWidthForCurrentDocument > unlabelled)
            }
        }

        @Test("Labels are read from the catalog in page order and resolve")
        func labelled() throws {
            let pdf = try labelledDocument(pageLabels: "0 << /S /r >> 2 << /S /D /P (A-) >>")
            let labels = ReaderWindowController.pageLabels(of: pdf)
            #expect(labels == ["i", "ii", "A-1", "A-2"])
            let jump = PageJump(labels: labels)
            #expect(jump.hasLabels)
            #expect(jump.resolve("a1") == 2)
            #expect(jump.resolve("3") == 2)
        }

        @Test("A file without /PageLabels offers no labels")
        func unlabelled() throws {
            let pdf = try labelledDocument(pageLabels: nil)
            let labels = ReaderWindowController.pageLabels(of: pdf)
            #expect(labels == [nil, nil, nil, nil])
            #expect(!PageJump(labels: labels).hasLabels)
        }

        @Test("Labels that only repeat the page number are not worth mentioning")
        func plainNumbers() throws {
            let pdf = try labelledDocument(pageLabels: "0 << /S /D >>")
            #expect(!PageJump(labels: ReaderWindowController.pageLabels(of: pdf)).hasLabels)
        }
    }
}
