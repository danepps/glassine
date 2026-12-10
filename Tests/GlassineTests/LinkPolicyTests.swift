import AppKit
import PDFKit
import Testing
import XCTest
@testable import Glassine

/// Real PDFKit clicks on real link annotations, in a window that is never
/// activated (see `ScanSelectionGestureTests`). Every way out is a seam, so
/// nothing is opened, shown or asked.
@MainActor
final class LinkAnnotationClickTests: XCTestCase {

    func testClickedLinkAnnotationsGoThroughThePolicy() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        let pdf = try XCTUnwrap(PDFDocument(data: data as Data))
        let page = try XCTUnwrap(pdf.page(at: 0))
        let targets = ["file:///x/setup.command", "smb://files.example.com/share",
                       "file:///x/Other.md", "https://example.com/"]
        for (index, target) in targets.enumerated() {
            let link = PDFAnnotation(bounds: CGRect(x: 72, y: 600 - CGFloat(index) * 100, width: 300, height: 40),
                                     forType: .link, withProperties: nil)
            link.action = PDFActionURL(url: try XCTUnwrap(URL(string: target)))
            page.addAnnotation(link)
        }
        let harness = ScanSelectionGestureTests.Harness(document: pdf, page: page)
        defer { harness.close() }
        let record = MacAppTests.LinkPolicyTests.Recorder(harness.view)
        for index in targets.indices {
            let center = CGPoint(x: 222, y: 620 - CGFloat(index) * 100)
            _ = harness.click(harness.point(center, on: page), count: 1)
        }
        XCTAssertEqual(record.revealed, [URL(fileURLWithPath: "/x/setup.command")])
        XCTAssertEqual(record.asked.map(\.absoluteString), ["smb://files.example.com/share"])
        XCTAssertEqual(record.documents, [URL(fileURLWithPath: "/x/Other.md")])
        XCTAssertEqual(record.opened.map(\.absoluteString), ["https://example.com/"],
                       "the unconfirmed smb link must not open")
    }
}

extension MacAppTests {
    /// One rule for every link a reader clicks, whether PDFKit read it from a
    /// link annotation or Glassine from the page's text. Nothing here opens,
    /// shows or launches anything: every way out is a seam.
    @MainActor
    @Suite("Link opening policy")
    struct LinkPolicyTests {

        /// An invented document location; nothing is read from it.
        nonisolated static let document = URL(fileURLWithPath: "/x/Docs/Reading.md")

        nonisolated static func file(_ path: String) -> URL { URL(fileURLWithPath: path) }

        nonisolated static let table: [(String, LinkPolicy.Action)] = [
            ("https://example.com/a?b=c", .open(URL(string: "https://example.com/a?b=c")!)),
            ("HTTP://example.com/", .open(URL(string: "HTTP://example.com/")!)),
            ("mailto:someone@example.com", .open(URL(string: "mailto:someone@example.com")!)),
            // Files Glassine reads open in Glassine, without the fragment.
            ("file:///x/Other.md#background", .openInGlassine(file("/x/Other.md"))),
            ("file:///x/Paper.PDF", .openInGlassine(file("/x/Paper.PDF"))),
            ("file:///x/Notes.markdown", .openInGlassine(file("/x/Notes.markdown"))),
            // Anything else on disk is shown, never opened.
            ("file:///x/setup.command", .revealInFinder(file("/x/setup.command"))),
            ("file:///x/Tool.app/", .revealInFinder(file("/x/Tool.app"))),
            ("file:///x/script.sh", .revealInFinder(file("/x/script.sh"))),
            ("file:///x/folder/", .revealInFinder(file("/x/folder"))),
            // A fragment that matched no heading in this document.
            ("file:///x/Docs/Reading.md#no-such-heading", .ignore),
            // Other schemes ask first, ftp included.
            ("smb://files.example.com/share", .confirm(URL(string: "smb://files.example.com/share")!)),
            ("shortcuts://run-shortcut?name=Example", .confirm(URL(string: "shortcuts://run-shortcut?name=Example")!)),
            ("ftp://ftp.example.com/pub/file.txt", .confirm(URL(string: "ftp://ftp.example.com/pub/file.txt")!)),
            ("javascript:alert(1)", .confirm(URL(string: "javascript:alert(1)")!)),
            ("x-apple.systempreferences:com.apple.preference", .confirm(URL(string: "x-apple.systempreferences:com.apple.preference")!)),
            // Glassine's own scheme is the file it names.
            ("glassine:///x/Other.md", .openInGlassine(file("/x/Other.md"))),
            ("glassine:///x/setup.command", .revealInFinder(file("/x/setup.command"))),
            ("glassine://open?page=3", .ignore),
            // A relative link is resolved against the document's folder.
            ("guide/setup.command", .revealInFinder(file("/x/Docs/guide/setup.command"))),
            ("../Other.md", .openInGlassine(file("/x/Other.md"))),
        ]

        @Test("Each kind of link gets its action", arguments: 0..<table.count)
        func decision(row: Int) throws {
            let (string, expected) = Self.table[row]
            let url = try #require(URL(string: string))
            #expect(LinkPolicy.action(for: url, document: Self.document) == expected, "\(string)")
        }

        @Test("A relative link with no document to resolve it against does nothing")
        func relativeWithoutDocument() throws {
            #expect(LinkPolicy.action(for: try #require(URL(string: "guide/setup.command")), document: nil) == .ignore)
        }

        /// The view's seams, recorded.
        @MainActor
        final class Recorder {
            var opened: [URL] = []
            var documents: [URL] = []
            var revealed: [URL] = []
            var asked: [URL] = []
            var answer = false

            init(_ view: ReaderPDFView) {
                view.openURL = { [unowned self] in opened.append($0) }
                view.openDocument = { [unowned self] in documents.append($0) }
                view.revealInFinder = { [unowned self] in revealed.append($0) }
                view.confirmOpen = { [unowned self] url, _, completion in
                    asked.append(url)
                    completion(answer)
                }
            }
        }

        @Test("A link annotation's address goes through the policy")
        func annotationClicks() throws {
            let view = ReaderPDFView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
            let record = Recorder(view)
            let delegate = try #require(view.delegate)
            func click(_ string: String) throws {
                delegate.pdfViewWillClick?(onLink: view, with: try #require(URL(string: string)))
            }

            try click("https://example.com/")
            #expect(record.opened.map(\.absoluteString) == ["https://example.com/"])

            try click("file:///x/setup.command")
            try click("file:///x/Tool.app/")
            #expect(record.revealed == [Self.file("/x/setup.command"), Self.file("/x/Tool.app")])

            try click("file:///x/Other.md")
            #expect(record.documents == [Self.file("/x/Other.md")])

            try click("smb://files.example.com/share")
            #expect(record.asked.map(\.absoluteString) == ["smb://files.example.com/share"])
            record.answer = true
            try click("shortcuts://run-shortcut?name=Example")
            #expect(record.opened.map(\.absoluteString) == ["https://example.com/",
                                                           "shortcuts://run-shortcut?name=Example"],
                    "only the confirmed one opens")
        }

        @Test("A link into another file goes through the policy too")
        func remoteGoTo() throws {
            let view = ReaderPDFView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
            let record = Recorder(view)
            let delegate = try #require(view.delegate)
            delegate.pdfViewOpenPDF?(view, forRemoteGoToAction:
                PDFActionRemoteGoTo(pageIndex: 2, at: .zero, fileURL: Self.file("/x/Other.pdf")))
            delegate.pdfViewOpenPDF?(view, forRemoteGoToAction:
                PDFActionRemoteGoTo(pageIndex: 0, at: .zero, fileURL: Self.file("/x/setup.command")))
            #expect(record.documents == [Self.file("/x/Other.pdf")])
            #expect(record.revealed == [Self.file("/x/setup.command")])
            #expect(record.opened.isEmpty)
        }
    }
}
