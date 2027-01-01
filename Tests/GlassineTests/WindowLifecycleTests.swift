import AppKit
import GlassineCore
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import Glassine

extension MacAppTests {
    /// Reader windows across their life: shown, shown again for a document
    /// that is already open, scrolled, and the app quitting. Real AppKit
    /// windows in the test process, as in the new-tab tests.
    @Suite("Reader window lifecycle", .serialized) @MainActor
    struct WindowLifecycleTests {

        /// Isolated defaults, the saved window frame put back, and every reader
        /// or Recents window that was already on screen kept out of tab-host
        /// selection for the length of `body`.
        private func withEnvironment(_ body: (URL) async throws -> Void) async throws {
            let app = NSApplication.shared
            Prefs.flushRecentDocumentWrites()
            let priorWindows = Set(app.windows.map(ObjectIdentifier.init))
            let visibleWindows = app.orderedWindows.filter {
                $0.isVisible && !$0.isMiniaturized
                    && ($0.tabbingIdentifier == ReaderWindowController.tabbingIdentifier
                        || $0.windowController is RecentsWindowController)
            }
            visibleWindows.forEach { $0.orderOut(nil) }

            let suite = "WindowLifecycleTests.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            let priorDefaults = Prefs.defaults
            Prefs.defaults = defaults
            let frameKey = "NSWindow Frame ReaderWindow"
            let frameValue = UserDefaults.standard.object(forKey: frameKey)
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("WindowLifecycle-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            defer {
                for window in app.windows where !priorWindows.contains(ObjectIdentifier(window)) {
                    window.close()
                }
                RecentsWindowController.shared.hide()
                if let frameValue { UserDefaults.standard.set(frameValue, forKey: frameKey) }
                else { UserDefaults.standard.removeObject(forKey: frameKey) }
                Prefs.flushRecentDocumentWrites()
                Prefs.defaults = priorDefaults
                defaults.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(at: folder)
                visibleWindows.reversed().forEach { $0.orderFront(nil) }
            }
            try await body(folder)
        }

        /// Three pages with a two-level outline: a chapter holding a section,
        /// so there is something to fold.
        private func outlinedPDF(at url: URL) throws {
            let pdf = PDFDocument()
            for index in 0..<3 {
                let page = PDFPage()
                page.setBounds(CGRect(x: 0, y: 0, width: 612, height: 792), for: .mediaBox)
                pdf.insert(page, at: index)
            }
            let root = PDFOutline()
            for (index, title) in ["Chapter One", "Chapter Two"].enumerated() {
                let page = try #require(pdf.page(at: index))
                let chapter = PDFOutline()
                chapter.label = title
                chapter.destination = PDFDestination(page: page, at: CGPoint(x: 0, y: 792))
                let section = PDFOutline()
                section.label = "\(title), first section"
                section.destination = PDFDestination(page: page, at: CGPoint(x: 0, y: 396))
                chapter.insertChild(section, at: 0)
                root.insertChild(chapter, at: index)
            }
            pdf.outlineRoot = root
            try #require(pdf.dataRepresentation()).write(to: url)
        }

        /// A document opened and registered with the shared document controller,
        /// as Finder, Open Recent and the Recents picker leave it.
        private func open(_ url: URL) throws -> (GlassineDocument, ReaderWindowController) {
            let document = try GlassineDocument(contentsOf: url, ofType: UTType.pdf.identifier)
            NSDocumentController.shared.addDocument(document)
            document.makeWindowControllers()
            document.showWindows()
            let controller = try #require(document.windowControllers.first as? ReaderWindowController)
            return (document, controller)
        }

        /// Open `url` again the way Finder, Open Recent and the Recents picker
        /// do, and wait for the document controller's answer.
        private func reopen(_ url: URL, expecting document: NSDocument) async throws {
            var reported: (NSDocument?, Bool)?
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) {
                document, alreadyOpen, _ in reported = (document, alreadyOpen)
            }
            try await spin(0.3)
            let (reopened, alreadyOpen) = try #require(reported)
            #expect(reopened === document && alreadyOpen)
        }

        /// What the app does when a reader window first becomes key.
        private func settle(_ reader: ReaderWindowController) {
            reader.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification,
                                                   object: reader.window))
        }

        private func descendants(of view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + descendants(of: $0) }
        }

        private func split(of controller: ReaderWindowController) throws -> NSSplitViewController {
            let window = try #require(controller.window)
            return try #require(window.contentViewController?.children.first as? NSSplitViewController)
        }

        /// The sidebar opened on the outline, with the first chapter folded.
        private func foldFirstChapter(
            _ reader: ReaderWindowController
        ) throws -> (sidebar: NSSplitViewItem, outline: NSOutlineView, chapter: Any) {
            let split = try split(of: reader)
            let sidebar = try #require(split.splitViewItems.first)
            sidebar.isCollapsed = false
            reader.showOutline(nil)
            let outline = try #require(descendants(of: sidebar.viewController.view)
                .compactMap { $0 as? NSOutlineView }.first)
            let chapter = try #require(outline.item(atRow: 0))
            #expect(outline.isItemExpanded(chapter))
            outline.collapseItem(chapter)
            #expect(!outline.isItemExpanded(chapter))
            return (sidebar, outline, chapter)
        }

        /// Main-queue work the reader schedules runs only while the test is
        /// suspended, not inside a nested run loop.
        private func spin(_ seconds: TimeInterval) async throws {
            try await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
        }

        // MARK: Opening a document that is already open

        @Test("Opening the frontmost document again keeps its sidebar and outline")
        func reopenFrontmost() async throws {
            try await withEnvironment { folder in
                let url = folder.appendingPathComponent("Alpha.pdf")
                try outlinedPDF(at: url)
                let (document, reader) = try open(url)
                defer { document.close() }
                settle(reader)
                let folded = try foldFirstChapter(reader)

                try await reopen(url, expecting: document)

                #expect(!folded.sidebar.isCollapsed, "the sidebar stays open")
                #expect(!folded.outline.isItemExpanded(folded.chapter), "the outline is not reloaded")
            }
        }

        /// A background tab is selected in place. (Switching tabs at all
        /// collapses the sidebar in the test process, with or without a
        /// `showWindow`, so only the outline is checked here.)
        @Test("Opening a background tab again selects it in place, outline untouched")
        func reopenBackgroundTab() async throws {
            try await withEnvironment { folder in
                let urlA = folder.appendingPathComponent("Alpha.pdf")
                let urlB = folder.appendingPathComponent("Beta.pdf")
                try outlinedPDF(at: urlA)
                try outlinedPDF(at: urlB)

                let (documentA, readerA) = try open(urlA)
                defer { documentA.close() }
                settle(readerA)
                let (documentB, readerB) = try open(urlB)
                defer { documentB.close() }
                let windowA = try #require(readerA.window)
                let windowB = try #require(readerB.window)
                let group = try #require(windowA.tabGroup)
                #expect(group.windows == [windowA, windowB])

                group.selectedWindow = windowA
                let folded = try foldFirstChapter(readerA)
                group.selectedWindow = windowB
                try await spin(0.2)

                try await reopen(urlA, expecting: documentA)

                #expect(group.windows == [windowA, windowB], "the reopened tab stays where it was")
                #expect(group.selectedWindow === windowA)
                #expect(!folded.outline.isItemExpanded(folded.chapter), "the outline is not reloaded")
            }
        }

        // MARK: Saving the reading position

        /// One page as tall as a continuous Markdown render: scrolling it never
        /// changes page.
        private func tallPDF(at url: URL) throws {
            let pdf = PDFDocument()
            let page = PDFPage()
            page.setBounds(CGRect(x: 0, y: 0, width: 612, height: 18_000), for: .mediaBox)
            pdf.insert(page, at: 0)
            try #require(pdf.dataRepresentation()).write(to: url)
        }

        /// Scroll the reader's clip view `distance` points down from the top.
        private func scroll(_ reader: ReaderWindowController, by distance: CGFloat) throws {
            let split = try split(of: reader)
            let view = try #require(split.splitViewItems.last?.viewController as? ReaderViewController)
            let documentView = try #require(view.pdfView.documentView)
            let clip = try #require(documentView.enclosingScrollView?.contentView)
            #expect(documentView.isFlipped)
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: documentView.bounds.minY + distance))
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
        }

        @Test("Scrolling within one page saves the reading position, throttled")
        func scrollSavesPosition() async throws {
            try await withEnvironment { folder in
                let url = folder.appendingPathComponent("Tall.pdf")
                try tallPDF(at: url)
                let (document, reader) = try open(url)
                defer { document.close() }
                reader.positionSaveInterval = 0.2
                try await spin(0.5)   // the restore pass, and the layout's own scrolls
                let before = Prefs.lastPosition(for: url)?.y
                #expect(before == nil || before! > 17_000)

                try scroll(reader, by: 6_000)
                try await spin(0.1)
                #expect(Prefs.lastPosition(for: url)?.y == before, "not on every scroll tick")
                try await spin(0.4)
                let saved = try #require(Prefs.lastPosition(for: url))
                #expect(saved.pageIndex == 0)
                #expect(saved.y < 18_000 - 5_000 && saved.y > 18_000 - 7_000)
            }
        }

        @Test("Quitting saves every open reader's position and finishes queued Recents writes")
        func terminationSaves() async throws {
            try await withEnvironment { folder in
                let url = folder.appendingPathComponent("Tall.pdf")
                try tallPDF(at: url)
                let (document, reader) = try open(url)
                defer { document.close() }
                reader.positionSaveInterval = 60
                try await spin(0.5)
                try scroll(reader, by: 6_000)
                try await spin(0.2)
                #expect(Prefs.lastPosition(for: url) == nil)

                final class Flag: @unchecked Sendable { var set = false }
                let queued = Flag()
                Prefs.performAfterRecentDocumentWrites {
                    Thread.sleep(forTimeInterval: 0.3)
                    queued.set = true
                }
                AppDelegate(startingUpdater: false)
                    .applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))

                #expect(queued.set, "queued Recents writes have finished")
                let saved = try #require(Prefs.lastPosition(for: url))
                #expect(saved.y < 18_000 - 5_000 && saved.y > 18_000 - 7_000)
            }
        }

        // MARK: Dock click

        /// AppKit reports no visible windows when every reader is minimised.
        /// Minimising here would animate into the Dock, so the reader stays on
        /// screen and the flag is passed as AppKit would pass it then.
        @Test("A Dock click with a reader still open does not bring up Recents")
        func reopenWithReaderOpen() async throws {
            try await withEnvironment { folder in
                let url = folder.appendingPathComponent("Alpha.pdf")
                try outlinedPDF(at: url)
                let (document, _) = try open(url)
                defer { document.close() }
                let recents = RecentsWindowController.shared
                recents.hide()
                let delegate = AppDelegate(startingUpdater: false)

                #expect(delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
                #expect(recents.window?.isVisible != true)

                document.close()
                #expect(delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
                #expect(recents.window?.isVisible == true, "with nothing open, Recents comes up")
            }
        }

        // MARK: Window frame

        /// `sizeWindowInitially` ignores `setFrameAutosaveName`'s result. Were
        /// the name refused for a second window while the first holds it, that
        /// window would keep its collapsed init frame, hidden when it joins a
        /// tab group but not when there is no host to join (every other reader
        /// minimised). Measured: the second window takes the name and the
        /// saved frame, so the result needs no handling; this holds that.
        @Test("A second reader window starts at the saved frame too")
        func secondWindowFrame() async throws {
            try await withEnvironment { folder in
                let saved = NSRect(x: 120, y: 80, width: 700, height: 600)
                UserDefaults.standard.set("120 80 700 600 0 0 1440 900",
                                          forKey: "NSWindow Frame ReaderWindow")
                let urlA = folder.appendingPathComponent("Alpha.pdf")
                let urlB = folder.appendingPathComponent("Beta.pdf")
                try outlinedPDF(at: urlA)
                try outlinedPDF(at: urlB)
                let documentA = try GlassineDocument(contentsOf: urlA, ofType: UTType.pdf.identifier)
                defer { documentA.close() }
                documentA.makeWindowControllers()
                documentA.showWindows()
                let documentB = try GlassineDocument(contentsOf: urlB, ofType: UTType.pdf.identifier)
                defer { documentB.close() }
                documentB.makeWindowControllers()
                let windowA = try #require(documentA.windowControllers.first?.window)
                let windowB = try #require(documentB.windowControllers.first?.window)

                #expect(windowB.frameAutosaveName == "ReaderWindow")
                #expect(windowA.frame.size == saved.size)
                #expect(windowB.frame.size == saved.size)
            }
        }

        // MARK: Find menu

        /// One page with a line of real text on it, so there is something to
        /// select.
        private func textPDF(at url: URL) throws {
            let data = NSMutableData()
            let consumer = try #require(CGDataConsumer(data: data))
            var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
            let context = try #require(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 72, y: 700)
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: "A sample sentence about tea.",
                attributes: [.font: NSFont.systemFont(ofSize: 14)]))
            CTLineDraw(line, context)
            context.endPDFPage()
            context.closePDF()
            try (data as Data).write(to: url)
        }

        @Test("Find Next, Find Previous and Use Selection for Find are disabled with nothing to use")
        func findMenuValidation() async throws {
            try await withEnvironment { folder in
                let url = folder.appendingPathComponent("Text.pdf")
                try textPDF(at: url)
                let (document, reader) = try open(url)
                defer { document.close() }
                let view = try #require(try split(of: reader).splitViewItems.last?.viewController
                    as? ReaderViewController)
                func enabled(_ action: Selector) -> Bool {
                    reader.validateMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
                }
                let next = #selector(ReaderWindowController.findNext(_:))
                let previous = #selector(ReaderWindowController.findPrevious(_:))
                let useSelection = #selector(ReaderWindowController.useSelectionForFind(_:))

                #expect(!enabled(next) && !enabled(previous) && !enabled(useSelection))

                let pdf = try #require(document.pdf)
                let page = try #require(pdf.page(at: 0))
                let selection = try #require(page.selection(for: CGRect(x: 60, y: 690, width: 400, height: 30)))
                try #require(selection.string?.contains("sentence") == true)
                view.pdfView.setCurrentSelection(selection, animate: false)
                #expect(enabled(useSelection))
                #expect(!enabled(next), "a selection is not a query")

                reader.useSelectionForFind(nil)
                #expect(enabled(next) && enabled(previous))

                view.pdfView.setCurrentSelection(nil, animate: false)
                #expect(!enabled(useSelection))
            }
        }

        // MARK: Print and Export

        /// Holds every job, and drops a waiting one when another arrives with
        /// the same key, as the real render queue does.
        private final class KeyedTypesetter: MarkdownTypesetter {
            var pending: [(key: String, completion: (Result<RenderedMarkdown, Error>) -> Void)] = []
            /// Every key asked for, in order, dropped jobs included.
            var requested: [String] = []

            func render(html: String, baseURL: URL?, key: String, layout: MarkdownLayout,
                        completion: @escaping (Result<RenderedMarkdown, Error>) -> Void) {
                requested.append(key)
                if let index = pending.firstIndex(where: { $0.key == key }) {
                    pending.remove(at: index).completion(.failure(MarkdownRenderError.superseded))
                }
                pending.append((key, completion))
            }

            func succeedFirst(height: CGFloat) {
                let pdf = PDFDocument()
                let page = PDFPage()
                page.setBounds(CGRect(x: 0, y: 0, width: 612, height: height), for: .mediaBox)
                pdf.insert(page, at: 0)
                pending.removeFirst().completion(.success(RenderedMarkdown(data: Data(), document: pdf)))
            }

            /// Ends the first job as a newer one would, which opens nothing.
            func dropFirst() {
                pending.removeFirst().completion(.failure(MarkdownRenderError.superseded))
            }

            func releaseIfIdle() {}
        }

        @Test("Two accepted exports can wait behind other work without cancelling one another")
        func reviewTwoExports() async throws {
            try await withEnvironment { folder in
                let url = folder.appendingPathComponent("Memo.md")
                try "# Memo".write(to: url, atomically: true, encoding: .utf8)
                Prefs.markdownLayout = .continuous
                let doc = try GlassineDocument(contentsOf: url, ofType: GlassineDocument.markdownType.identifier)
                defer { doc.close() }
                let printer = KeyedTypesetter()
                doc.markdownTypesetter = printer
                doc.makeWindowControllers()
                try #require(printer.pending.count == 1)
                printer.succeedFirst(height: 18_000)
                try #require(doc.needsPaginatedOutput)
                var completed = 0
                for _ in 0..<2 {
                    doc.paginatedDocumentForOutput { result in
                        switch result {
                        case .success: completed += 1
                        case .failure: Issue.record("An accepted export was lost")
                        }
                    }
                }
                // Either two independent jobs or one shared render with two completions works.
                while !printer.pending.isEmpty { printer.succeedFirst(height: 792) }
                #expect(completed == 2)
            }
        }

        @Test("A print queued behind an export of a continuous document does not cancel it")
        func printDoesNotSupersedeExport() async throws {
            try await withEnvironment { folder in
                let url = folder.appendingPathComponent("Memo.md")
                try "# Memo\n\nSome text.".write(to: url, atomically: true, encoding: .utf8)
                Prefs.markdownLayout = .continuous
                let document = try GlassineDocument(contentsOf: url,
                                                    ofType: GlassineDocument.markdownType.identifier)
                defer { document.close() }
                let typesetter = KeyedTypesetter()
                document.markdownTypesetter = typesetter
                document.makeWindowControllers()
                try #require(typesetter.pending.count == 1)
                typesetter.succeedFirst(height: 18_000)
                try #require(document.needsPaginatedOutput)
                let reader = try #require(document.windowControllers.first as? ReaderWindowController)

                var exported: Result<Data, Error>?
                document.pdfDataForExport { exported = $0 }
                // Neither typeset job is ever finished, so no print panel opens.
                reader.printReaderDocument(nil)

                #expect(typesetter.pending.count == 2)
                #expect(exported == nil, "the export is still waiting for its render")
            }
        }

        @Test("Print chosen again while the first is still being typeset is ignored")
        func printWhilePreparingIsIgnored() async throws {
            try await withEnvironment { folder in
                let url = folder.appendingPathComponent("Memo.md")
                try "# Memo\n\nSome text.".write(to: url, atomically: true, encoding: .utf8)
                Prefs.markdownLayout = .continuous
                let document = try GlassineDocument(contentsOf: url,
                                                    ofType: GlassineDocument.markdownType.identifier)
                defer { document.close() }
                let typesetter = KeyedTypesetter()
                document.markdownTypesetter = typesetter
                document.makeWindowControllers()
                try #require(typesetter.pending.count == 1)
                typesetter.succeedFirst(height: 18_000)
                try #require(document.needsPaginatedOutput)
                let reader = try #require(document.windowControllers.first as? ReaderWindowController)
                let before = typesetter.requested.count

                // No job is ever finished with a document, so no print panel opens.
                reader.printReaderDocument(nil)
                reader.printReaderDocument(nil)
                #expect(typesetter.requested.count == before + 1, "the second Print is not typeset")
                #expect(reader.isPreparingPrint)

                // Once the typeset ends, however it ends, Print works again.
                typesetter.dropFirst()
                #expect(!reader.isPreparingPrint)
                reader.printReaderDocument(nil)
                #expect(typesetter.requested.count == before + 2)
                typesetter.dropFirst()
            }
        }
    }
}
