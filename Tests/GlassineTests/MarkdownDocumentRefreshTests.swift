import AppKit
import GlassineCore
import PDFKit
import Testing
@testable import Glassine

/// Holds completions so document state can be checked before, after, and out
/// of order with a render. Pages are real PDFKit objects; WebKit is not needed
/// to inject an otherwise rare typesetting failure.
@MainActor
final class ControlledMarkdownTypesetter: MarkdownTypesetter {
    struct Request {
        let html: String
        let baseURL: URL?
        let completion: (Result<RenderedMarkdown, Error>) -> Void
    }
    var requests: [Request] = []

    func render(html: String, baseURL: URL?, key: String, layout: MarkdownLayout,
                completion: @escaping (Result<RenderedMarkdown, Error>) -> Void) {
        requests.append(Request(html: html, baseURL: baseURL, completion: completion))
    }

    @discardableResult
    func succeed(_ index: Int) -> PDFDocument {
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        requests[index].completion(.success(RenderedMarkdown(data: Data(), document: pdf)))
        return pdf
    }

    func fail(_ index: Int) {
        requests[index].completion(.failure(MarkdownRenderError.timedOut))
    }

    func releaseIfIdle() {}
}

extension MacAppTests {
    @MainActor
    @Suite("Markdown document refresh", .serialized)
    struct MarkdownDocumentRefreshTests {
        private let originalText = "# Original revision\n\nThe original text."
        private let updatedText = "# Updated revision\n\nThe important updated text."

        private func withIsolatedDefaults(_ body: () async throws -> Void) async throws {
            Prefs.flushRecentDocumentWrites()
            let name = "com.epps.Glassine.refresh-tests.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: name))
            let previous = Prefs.defaults
            Prefs.defaults = defaults
            defer {
                Prefs.flushRecentDocumentWrites()
                Prefs.defaults = previous
                defaults.removePersistentDomain(forName: name)
            }
            _ = NSApplication.shared
            try await body()
        }

        private func withDocument(
            _ body: (GlassineDocument, URL, ControlledMarkdownTypesetter) async throws -> Void
        ) async throws {
            try await withIsolatedDefaults {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("GlassineRefresh-\(UUID()).md")
                try originalText.write(to: url, atomically: true, encoding: .utf8)
                defer { try? FileManager.default.removeItem(at: url) }
                let document = try GlassineDocument(contentsOf: url, ofType: GlassineDocument.markdownType.identifier)
                let typesetter = ControlledMarkdownTypesetter()
                document.markdownTypesetter = typesetter
                document.makeWindowControllers()
                defer { document.close() }
                try #require(typesetter.requests.count == 1)
                typesetter.succeed(0)
                try await body(document, url, typesetter)
            }
        }

        private func save(_ text: String, to url: URL, document: GlassineDocument) throws {
            try text.write(to: url, atomically: true, encoding: .utf8)
            document.presentedItemDidChange()
        }

        private func waitForRequests(_ count: Int, in typesetter: ControlledMarkdownTypesetter) async throws {
            let deadline = Date().addingTimeInterval(5)
            while typesetter.requests.count < count && Date() < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            try #require(typesetter.requests.count == count)
        }

        /// The 1.13.0 crash: a save by another program landed while text was
        /// being selected, the view's document was swapped mid-drag, and
        /// AppKit's selection manager touched the freed document when the
        /// press ended.
        @Test("A render that lands during a press waits until the press ends")
        func replacementHeldDuringPress() async throws {
            try await withDocument { document, url, typesetter in
                let controller = try #require(document.windowControllers.first as? ReaderWindowController)
                let split = try #require(controller.window?.contentViewController?.children.first as? NSSplitViewController)
                let reader = try #require(split.splitViewItems.last?.viewController as? ReaderViewController)
                let original = try #require(reader.pdfView.document)
                var pressing = true
                controller.isPressInProgress = { pressing }

                try save(updatedText, to: url, document: document)
                try await waitForRequests(2, in: typesetter)
                let replacement = typesetter.succeed(1)
                #expect(document.pdf === replacement)
                #expect(reader.pdfView.document === original, "swapped mid-press")
                #expect(controller.isHoldingReplacement)
                #expect(!document.canPrint)
                var rejected = false
                document.pdfDataForExport { if case .failure = $0 { rejected = true } }
                #expect(rejected)

                pressing = false
                let deadline = Date().addingTimeInterval(5)
                while reader.pdfView.document !== replacement && Date() < deadline {
                    try await Task.sleep(for: .milliseconds(25))
                }
                #expect(reader.pdfView.document === replacement)
                #expect(!controller.isHoldingReplacement)
                #expect(document.canPrint)
            }
        }

        /// A text selection drag can outlast the hold limit; swapping then is
        /// the same crash as swapping at once.
        @Test("A press still held past the limit keeps the old document; it installs once after release")
        func replacementHeldPastLimitWhileButtonDown() async throws {
            try await withDocument { document, url, typesetter in
                let controller = try #require(document.windowControllers.first as? ReaderWindowController)
                let split = try #require(controller.window?.contentViewController?.children.first as? NSSplitViewController)
                let reader = try #require(split.splitViewItems.last?.viewController as? ReaderViewController)
                let original = try #require(reader.pdfView.document)
                var pressing = true
                controller.replacementHoldLimit = 0.2
                controller.isPressInProgress = { pressing }
                controller.isPhysicalPressActive = { pressing }

                try save(updatedText, to: url, document: document)
                try await waitForRequests(2, in: typesetter)
                let replacement = typesetter.succeed(1)
                try await Task.sleep(for: .milliseconds(700))
                #expect(reader.pdfView.document === original, "swapped while the button was down")
                #expect(controller.isHoldingReplacement)

                pressing = false
                let deadline = Date().addingTimeInterval(5)
                while reader.pdfView.document !== replacement && Date() < deadline {
                    try await Task.sleep(for: .milliseconds(25))
                }
                #expect(reader.pdfView.document === replacement)
                #expect(!controller.isHoldingReplacement)
            }
        }

        @Test("A recognizer stuck past the limit with no button down does not hold the view forever")
        func stuckRecognizerReleasedAfterLimit() async throws {
            try await withDocument { document, url, typesetter in
                let controller = try #require(document.windowControllers.first as? ReaderWindowController)
                let split = try #require(controller.window?.contentViewController?.children.first as? NSSplitViewController)
                let reader = try #require(split.splitViewItems.last?.viewController as? ReaderViewController)
                controller.replacementHoldLimit = 0.2
                controller.isPressInProgress = { true }
                controller.isPhysicalPressActive = { false }

                try save(updatedText, to: url, document: document)
                try await waitForRequests(2, in: typesetter)
                let replacement = typesetter.succeed(1)
                let deadline = Date().addingTimeInterval(5)
                while reader.pdfView.document !== replacement && Date() < deadline {
                    try await Task.sleep(for: .milliseconds(25))
                }
                #expect(reader.pdfView.document === replacement)
                #expect(!controller.isHoldingReplacement)
            }
        }

        @Test("With no press, a render is installed at once")
        func replacementInstalledWithoutPress() async throws {
            try await withDocument { document, url, typesetter in
                let controller = try #require(document.windowControllers.first as? ReaderWindowController)
                let split = try #require(controller.window?.contentViewController?.children.first as? NSSplitViewController)
                let reader = try #require(split.splitViewItems.last?.viewController as? ReaderViewController)
                controller.isPressInProgress = { false }
                try save(updatedText, to: url, document: document)
                try await waitForRequests(2, in: typesetter)
                let replacement = typesetter.succeed(1)
                #expect(reader.pdfView.document === replacement)
                #expect(!controller.isHoldingReplacement)
            }
        }

        @Test("Saving identical bytes retries a failed refresh, then resumes deduplication")
        func retryFailedRefresh() async throws {
            try await withDocument { document, url, typesetter in
                let original = try #require(document.pdf)
                try save(updatedText, to: url, document: document)
                try await waitForRequests(2, in: typesetter)
                typesetter.fail(1)
                #expect(document.pdf === original)

                try save(updatedText, to: url, document: document)
                try await waitForRequests(3, in: typesetter)
                #expect(typesetter.requests[2].html.contains("important updated text"))
                let replacement = typesetter.succeed(2)
                #expect(document.pdf === replacement)

                try save(updatedText, to: url, document: document)
                try await Task.sleep(for: .milliseconds(600))
                #expect(typesetter.requests.count == 3 && document.pdf === replacement)
            }
        }

        @Test("Pending identical saves coalesce, but reverting to earlier text supersedes the pending render")
        func pendingRefreshAndRevertedContent() async throws {
            try await withDocument { document, url, typesetter in
                let original = try #require(document.pdf)
                try save(updatedText, to: url, document: document)
                try await waitForRequests(2, in: typesetter)
                try save(updatedText, to: url, document: document)
                try await Task.sleep(for: .milliseconds(600))
                #expect(typesetter.requests.count == 2)

                try save(originalText, to: url, document: document)
                try await waitForRequests(3, in: typesetter)
                typesetter.succeed(1)
                #expect(document.pdf === original, "The superseded text must never replace the visible PDF")
                let restored = typesetter.succeed(2)
                #expect(document.pdf === restored)
            }
        }

        @Test("An unchanged save also retries a failed typography change")
        func retryFailedStyleChange() async throws {
            try await withDocument { document, url, typesetter in
                Prefs.markdownFontSize = 13
                try #require(typesetter.requests.count == 2)
                typesetter.fail(1)
                try save(originalText, to: url, document: document)
                try await waitForRequests(3, in: typesetter)
                let replacement = typesetter.succeed(2)
                #expect(document.pdf === replacement)
            }
        }

        @Test("A retained closed reader ignores typography changes and late renders")
        func preferencesAfterClose() async throws {
            try await withDocument { document, _, typesetter in
                let original = try #require(document.pdf)
                Prefs.markdownFontSize = 13
                Prefs.markdownFontSize = 14
                try #require(typesetter.requests.count == 3)
                document.close()
                let observer = NotificationCenter.default.addObserver(
                    forName: .glassineDocumentDidReplacePDF, object: document, queue: .main
                ) { _ in Issue.record("A closed reader installed a replacement PDF") }
                defer { NotificationCenter.default.removeObserver(observer) }
                let windows = NSApplication.shared.windows.count

                Prefs.markdownFontSize = 15
                #expect(typesetter.requests.count == 3)
                typesetter.succeed(1)
                typesetter.fail(2)
                #expect(document.pdf === original)
                #expect(NSApplication.shared.windows.count == windows)
            }
        }

        @Test("Moving unchanged Markdown retires the old base URL, including pending renders")
        func movedMarkdownRendersWithNewBaseURL() async throws {
            try await withDocument { doc, url, printer in
                let original = try #require(doc.pdf)
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                let moved = folder.appendingPathComponent(url.lastPathComponent)
                try originalText.write(to: moved, atomically: true, encoding: .utf8)
                Prefs.markdownFontSize = 13
                try #require(printer.requests.count == 2)
                doc.fileURL = moved
                printer.succeed(1)
                #expect(doc.pdf === original)
                try await waitForRequests(3, in: printer)
                #expect(printer.requests[2].baseURL == moved)
                let installed = printer.succeed(2)
                #expect(doc.pdf === installed)
            }
        }

        @Test("An edit between the initial read and watcher setup reaches the reader")
        func reviewOpeningGap() async throws {
            try await withIsolatedDefaults {
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("GlassineOpenGap-\(UUID()).md")
                defer { try? FileManager.default.removeItem(at: url) }
                try originalText.write(to: url, atomically: true, encoding: .utf8)
                let doc = try GlassineDocument(contentsOf: url, ofType: GlassineDocument.markdownType.identifier)
                defer { doc.close() }
                let printer = ControlledMarkdownTypesetter()
                doc.markdownTypesetter = printer
                try updatedText.write(to: url, atomically: true, encoding: .utf8)
                doc.makeWindowControllers()
                // No subsequent save. Complete every requested render in order.
                let deadline = Date().addingTimeInterval(5)
                var next = 0
                while Date() < deadline {
                    while next < printer.requests.count {
                        let request = printer.requests[next]
                        let rendered = printer.succeed(next)
                        next += 1
                        if request.html.contains("important updated text"), doc.pdf === rendered { return }
                    }
                    try await Task.sleep(for: .milliseconds(25))
                }
                Issue.record("Only the original text reached the reader")
            }
        }

        @Test("Continuous output uses the displayed text throughout a failed refresh")
        func reviewContinuousOutput() async throws {
            try await withDocument { doc, url, printer in
                if !doc.isContinuousMarkdown {
                    Prefs.markdownLayout = .continuous
                    try await waitForRequests(2, in: printer)
                    printer.succeed(1)
                }
                try #require(doc.isContinuousMarkdown)
                let visible = try #require(doc.pdf)
                let refresh = printer.requests.count
                try save(updatedText, to: url, document: doc)
                try await waitForRequests(refresh + 1, in: printer)
                try #require(printer.requests[refresh].html.contains("important updated text"))
                for stage in ["pending", "failed"] {
                    if stage == "failed" { printer.fail(refresh) }
                    try #require(doc.pdf === visible)
                    for purpose in ["print", "export"] {
                        let index = printer.requests.count
                        doc.paginatedDocumentForOutput(purpose: purpose) { _ in }
                        try await waitForRequests(index + 1, in: printer)
                        let html = printer.requests[index].html
                        #expect(html.contains("The original text"), "\(purpose), \(stage)")
                        #expect(!html.contains("important updated text"), "\(purpose), \(stage)")
                        printer.succeed(index)
                    }
                }
            }
        }

        @Test("Export remains paginated while switching away from Continuous")
        func exportDuringLayoutTransition() async throws {
            try await withIsolatedDefaults {
                Prefs.markdownLayout = .continuous
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("GlassineOutput-\(UUID()).md")
                let body = "# Export fixture\n\n" + (1...100).map {
                    "Paragraph \($0) with text for a long document.\n\n"
                }.joined()
                try body.write(to: url, atomically: true, encoding: .utf8)
                defer { try? FileManager.default.removeItem(at: url) }
                let document = try GlassineDocument(contentsOf: url, ofType: GlassineDocument.markdownType.identifier)
                document.makeWindowControllers()
                defer { document.close() }
                let deadline = Date().addingTimeInterval(30)
                while document.pdf == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(25)) }
                let original = try #require(document.pdf)
                try #require(document.isContinuousMarkdown && original.pageCount == 1)
                try #require((original.page(at: 0)?.bounds(for: .mediaBox).height ?? 0) > 792)

                // Hold just the display render. Export still uses the actual
                // WebKit typesetter while that layout change is pending.
                let pending = ControlledMarkdownTypesetter()
                document.markdownTypesetter = pending
                Prefs.markdownLayout = .pages
                document.markdownTypesetter = nil
                try #require(pending.requests.count == 1 && document.pdf === original)
                #expect(document.needsPaginatedOutput && document.canPrint)
                var result: Result<Data, Error>?
                document.pdfDataForExport { result = $0 }
                let outputDeadline = Date().addingTimeInterval(30)
                while result == nil && Date() < outputDeadline { try await Task.sleep(for: .milliseconds(25)) }
                let completed = try #require(result)
                let exported = try #require(PDFDocument(data: completed.get()))
                #expect(exported.pageCount > 1)
                for index in 0..<exported.pageCount {
                    #expect(exported.page(at: index)?.bounds(for: .mediaBox).size == CGSize(width: 612, height: 792))
                }
                #expect(exported.string?.contains("Paragraph 100") == true)
                #expect(document.pdf === original, "Export must not replace the on-screen document")
            }
        }
    }
}
