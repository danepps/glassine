import AppKit
import CoreText
import GlassineCore
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import Glassine

extension MacAppTests {
    /// A PDF rewritten by another program (a LaTeX build, a script) is
    /// reloaded in place, the way a Markdown file is re-rendered -- but
    /// Glassine's own highlight saves into the same file are not.
    @MainActor
    @Suite("PDF live reload", .serialized)
    struct PDFLiveReloadTests {

        private static func pdfData(pages: Int) throws -> Data {
            let data = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: 612, height: 792)
            let consumer = try #require(CGDataConsumer(data: data))
            let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
            for index in 0..<pages {
                context.beginPDFPage(nil)
                let string = NSAttributedString(string: "Page \(index + 1) of a document to reload.", attributes: [
                    .font: CTFontCreateWithName("Helvetica" as CFString, 16, nil)
                ])
                CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(string),
                    CFRange(location: 0, length: 0), CGPath(rect: box.insetBy(dx: 48, dy: 48), transform: nil), nil),
                    context)
                context.endPDFPage()
            }
            context.closePDF()
            return data as Data
        }

        private func withDocument(modified: Date? = nil,
                                  _ body: (GlassineDocument, URL) async throws -> Void) async throws {
            _ = NSApplication.shared
            Prefs.flushRecentDocumentWrites()
            let name = "com.epps.Glassine.pdf-reload-tests.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: name))
            let previous = Prefs.defaults
            Prefs.defaults = defaults
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("GlassinePDFReload-\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer {
                Prefs.flushRecentDocumentWrites()
                Prefs.defaults = previous
                defaults.removePersistentDomain(forName: name)
                try? FileManager.default.removeItem(at: folder)
            }
            let url = folder.appendingPathComponent("Build.pdf")
            try Self.pdfData(pages: 2).write(to: url)
            if let modified {
                try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
            }
            let document = try GlassineDocument(contentsOf: url, ofType: UTType.pdf.identifier)
            document.undoManager?.groupsByEvent = false
            document.makeWindowControllers()
            defer { document.close() }
            // Let the watcher open its sources before anything is written.
            try await Task.sleep(for: .milliseconds(150))
            try await body(document, url)
        }

        /// Highlights reach the change count through undo groups, as in
        /// HighlightsTests.
        @discardableResult
        private func highlight(_ document: GlassineDocument) throws -> Int {
            let selection = try #require(document.pdf?.selectionForEntireDocument)
            document.undoManager?.beginUndoGrouping()
            let added = document.addHighlight(selection: selection, color: .yellow)
            document.undoManager?.endUndoGrouping()
            return added.count
        }

        private func waitUntil(_ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(5)
            while !condition() && Date() < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            try #require(condition())
        }

        @Test("A PDF rewritten by another program is reloaded")
        func outsideRewriteReloads() async throws {
            try await withDocument { document, url in
                let original = try #require(document.pdf)
                #expect(original.pageCount == 2)
                // Written directly, as a TeX engine or script does: no file
                // coordination, so only the vnode watcher can see it.
                try Self.pdfData(pages: 3).write(to: url, options: .atomic)
                try await waitUntil { document.pdf !== original }
                #expect(document.pdf?.pageCount == 3)
                #expect(!document.isDocumentEdited)
            }
        }

        @Test("Glassine's own highlight save is not reloaded")
        func ownSaveIsNotReloaded() async throws {
            try await withDocument { document, _ in
                let pdf = try #require(document.pdf)
                #expect(try highlight(document) > 0)
                #expect(document.isDocumentEdited)
                var saveError: Error?
                var saved = false
                document.flushHighlights { error in saveError = error; saved = true }
                try await waitUntil { saved }
                #expect(saveError == nil)
                // Past the watcher's debounce: a reload would have replaced the
                // document by now.
                try await Task.sleep(for: .milliseconds(700))
                #expect(document.pdf === pdf)
                #expect(document.savedHighlights.count == 2)
            }
        }

        @Test("An outside rewrite wins over highlights not yet saved; they are offered back and not saved over it")
        func outsideRewriteBeatsPendingHighlights() async throws {
            try await withDocument { document, url in
                let pdf = try #require(document.pdf)
                let added = try highlight(document)
                #expect(added > 0)
                #expect(document.isDocumentEdited)
                var offered: (markdown: String, count: Int)?
                document.lostHighlightsHandler = { markdown, count in offered = (markdown, count) }
                let rebuilt = try Self.pdfData(pages: 4)
                try rebuilt.write(to: url, options: .atomic)
                try await waitUntil { document.pdf !== pdf }
                #expect(document.pdf?.pageCount == 4)
                #expect(!document.isDocumentEdited)
                #expect(document.savedHighlights.isEmpty)
                let lost = try #require(offered)
                #expect(lost.count == added)
                #expect(lost.markdown.contains("# Highlights"))
                #expect(lost.markdown.contains("document to reload"))
                // Past the 1.5 s highlight debounce: the cancelled save must not
                // have written the old pages back.
                try await Task.sleep(for: .milliseconds(1800))
                #expect(try Data(contentsOf: url) == rebuilt)
                #expect(!document.isDocumentEdited)
            }
        }

        /// A writer that rewrites the file in place, slowly, delivers nothing
        /// to the watcher until it stops; the highlight save can fire first.
        @Test("A highlight save that fires during a slow in-place rewrite does not write over it")
        func saveDuringInPlaceRewriteDefers() async throws {
            try await withDocument { document, url in
                let pdf = try #require(document.pdf)
                let added = try highlight(document)
                #expect(added > 0)
                var offered: (markdown: String, count: Int)?
                document.lostHighlightsHandler = { markdown, count in offered = (markdown, count) }
                // The writer has truncated the file and written its header,
                // nothing a PDF can be read from yet.
                let rebuilt = try Self.pdfData(pages: 4)
                let handle = try FileHandle(forWritingTo: url)
                try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: rebuilt.prefix(16))
                // The debounced save fires now, before the watcher has heard.
                var saved = false
                var saveError: Error?
                document.flushHighlights { error in saveError = error; saved = true }
                try await waitUntil { saved }
                #expect((saveError as? GlassineDocument.PDFSaveConflict) == .unavailable)
                #expect(try Data(contentsOf: url) == rebuilt.prefix(16),
                        "the save must not replace a file another program is writing")
                #expect(document.pdf === pdf, "a half-written file cannot be loaded")
                #expect(document.isDocumentEdited, "the highlights are still unsaved")
                // Past the highlight debounce: nothing left armed writes either.
                try await Task.sleep(for: .milliseconds(1800))
                #expect(try Data(contentsOf: url) == rebuilt.prefix(16))
                // The writer finishes; the file on disk wins, and the highlights
                // are offered back.
                try handle.write(contentsOf: rebuilt.dropFirst(16))
                try handle.close()
                try await waitUntil { document.pdf !== pdf }
                #expect(document.pdf?.pageCount == 4)
                #expect(!document.isDocumentEdited)
                #expect(offered?.count == added)
                try await Task.sleep(for: .milliseconds(1800))
                #expect(try Data(contentsOf: url) == rebuilt)
            }
        }

        @Test("A reload that fails on a half-written file leaves no armed save to write over it")
        func failedReloadLeavesNoOverwrite() async throws {
            try await withDocument { document, url in
                let pdf = try #require(document.pdf)
                let added = try highlight(document)   // arms the 1.5 s save
                var offered: Int?
                document.lostHighlightsHandler = { _, count in offered = count }
                let rebuilt = try Self.pdfData(pages: 4)
                let handle = try FileHandle(forWritingTo: url)
                try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: rebuilt.prefix(16))
                // The watcher's reload fails on the fragment, then the armed
                // save fires.
                try await Task.sleep(for: .milliseconds(2000))
                #expect(try Data(contentsOf: url) == rebuilt.prefix(16))
                #expect(document.pdf === pdf)
                #expect(document.isDocumentEdited)
                try handle.write(contentsOf: rebuilt.dropFirst(16))
                try handle.close()
                try await waitUntil { document.pdf !== pdf }
                #expect(document.pdf?.pageCount == 4)
                #expect(offered == added)
                #expect(try Data(contentsOf: url) == rebuilt)
            }
        }

        @Test("A highlight save after an unnoticed complete rewrite reloads instead of saving")
        func saveAfterUnnoticedRewriteReloads() async throws {
            try await withDocument { document, url in
                let pdf = try #require(document.pdf)
                let added = try highlight(document)
                var offered: Int?
                document.lostHighlightsHandler = { _, count in offered = count }
                let rebuilt = try Self.pdfData(pages: 3)
                try rebuilt.write(to: url)
                // Inside the watcher's debounce: only the save's own check can
                // see the new revision.
                var saveError: Error?
                var saved = false
                document.flushHighlights { error in saveError = error; saved = true }
                try await waitUntil { saved }
                #expect((saveError as? GlassineDocument.PDFSaveConflict) == .replaced)
                #expect(try Data(contentsOf: url) == rebuilt)
                #expect(document.pdf !== pdf)
                #expect(document.pdf?.pageCount == 3)
                #expect(!document.isDocumentEdited)
                #expect(offered == added)
            }
        }

        @Test("A delayed event for an already reloaded PDF preserves edits on that revision")
        func reviewDuplicateReload() async throws {
            try await withDocument { document, url in
                var offers = 0
                document.lostHighlightsHandler = { _, _ in offers += 1 }
                let a = try #require(document.pdf)
                let initialCount = try highlight(document)
                try #require(initialCount > 0)
                try Self.pdfData(pages: 3).write(to: url)
                // Trigger the preflight before the watcher delivers this same write.
                var finished = false
                document.flushHighlights { _ in finished = true }
                try await waitUntil { finished }
                let b = try #require(document.pdf)
                try #require(b !== a && b.pageCount == 3)
                try #require(offers == 1)
                let added = try highlight(document)
                try #require(added > 0)
                // Exercise the same signature gate even if a vnode event was coalesced.
                document.presentedItemDidChange()
                // Past the 250 ms watcher interval, before the 1.5 s autosave.
                try await Task.sleep(for: .milliseconds(700))
                #expect(document.pdf === b)
                #expect(document.savedHighlights.count == added)
                #expect(document.undoManager?.canUndo == true)
                #expect(offers == 1)
                // The duplicate guard must not swallow a genuinely newer C.
                try Self.pdfData(pages: 4).write(to: url, options: .atomic)
                try await waitUntil { document.pdf?.pageCount == 4 }
                #expect(offers == 2)
            }
        }

        @Test("A same-size replacement with a preserved timestamp wins before the watcher fires")
        func replacementBeforeSave() async throws {
            let modified = Date(timeIntervalSince1970: 1_700_000_000)
            try await withDocument(modified: modified) { document, url in
                let original = try Data(contentsOf: url)
                let added = try highlight(document)
                try #require(added > 0)
                var lost: Int?
                document.lostHighlightsHandler = { _, count in lost = count }
                try original.write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
                let error = await AuthorFixture.flush(document)
                #expect((error as? GlassineDocument.PDFSaveConflict) == .replaced)
                #expect(lost == added)
                #expect(try Data(contentsOf: url) == original)
            }
        }

        private func recentPaths() -> [String] {
            Prefs.flushRecentDocumentWrites()
            return Prefs.recentDocuments.map(\.path)
        }

        @Test("An outside rewrite does not move the PDF up Recents; opening and Save As record it")
        func reloadLeavesRecentsAlone() async throws {
            try await withDocument { document, url in
                #expect(recentPaths().first == url.standardizedFileURL.path, "opening records it")
                // Something else is opened later.
                let other = url.deletingLastPathComponent().appendingPathComponent("Other.pdf")
                try Self.pdfData(pages: 1).write(to: other)
                Prefs.noteRecentDocument(other, pageCount: 1)
                #expect(recentPaths().first == other.standardizedFileURL.path)
                let pdf = try #require(document.pdf)
                try Self.pdfData(pages: 3).write(to: url, options: .atomic)
                try await waitUntil { document.pdf !== pdf }
                #expect(recentPaths().first == other.standardizedFileURL.path,
                        "a reload is not an open")
                // Save As records the new location.
                let copy = url.deletingLastPathComponent().appendingPathComponent("Copy.pdf")
                var saveError: Error?
                var saved = false
                document.save(to: copy, ofType: UTType.pdf.identifier, for: .saveAsOperation) { error in
                    saveError = error; saved = true
                }
                try await waitUntil { saved }
                #expect(saveError == nil)
                #expect(recentPaths().first == copy.standardizedFileURL.path)
            }
        }

        @Test("An outside rewrite after highlights were saved offers nothing back")
        func outsideRewriteAfterSaveOffersNothing() async throws {
            try await withDocument { document, url in
                #expect(try highlight(document) > 0)
                var saved = false
                document.flushHighlights { _ in saved = true }
                try await waitUntil { saved }
                #expect(!document.isDocumentEdited)
                // Past the watcher's debounce, so our own save has settled.
                try await Task.sleep(for: .milliseconds(700))
                var offered = false
                document.lostHighlightsHandler = { _, _ in offered = true }
                let pdf = try #require(document.pdf)
                try Self.pdfData(pages: 3).write(to: url, options: .atomic)
                try await waitUntil { document.pdf !== pdf }
                #expect(document.pdf?.pageCount == 3)
                #expect(!offered)
            }
        }
    }
}
