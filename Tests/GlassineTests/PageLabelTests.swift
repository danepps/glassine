import Foundation
import GlassineCore
import PDFKit
import Testing
@testable import Glassine

extension MacAppTests {
    @Suite("Go to Page labels") @MainActor
    struct PageLabelTests {

        /// A four-page PDF numbered i, ii, A-1, A-2. Written by hand because
        /// CoreGraphics cannot write /PageLabels; PDFKit rebuilds the xref, so
        /// the offsets only need to be close.
        private func labelledDocument(pageLabels: String?) throws -> PDFDocument {
            var objects = ["<< /Type /Catalog /Pages 2 0 R"
                           + (pageLabels.map { " /PageLabels << /Nums [\($0)] >>" } ?? "") + " >>",
                           "<< /Type /Pages /Count 4 /Kids [3 0 R 4 0 R 5 0 R 6 0 R] >>"]
            for _ in 0..<4 {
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
            return try #require(PDFDocument(data: Data(text.utf8)))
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
