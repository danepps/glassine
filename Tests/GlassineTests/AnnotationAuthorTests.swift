import AppKit
import CoreText
import GlassineCore
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import Glassine

/// Shared by the author suites: an isolated preferences store, a two-page PDF,
/// and the authors a saved file really holds.
@MainActor
enum AuthorFixture {
    static func withIsolatedPrefs(_ body: () async throws -> Void) async throws {
        Prefs.flushRecentDocumentWrites()
        let name = "com.epps.Glassine.author-tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        let previous = Prefs.defaults
        Prefs.defaults = defaults
        defer {
            Prefs.flushRecentDocumentWrites()
            Prefs.defaults = previous
            defaults.removePersistentDomain(forName: name)
        }
        try await body()
    }

    /// `prepare` adds what the file should already hold when it is opened.
    static func document(prepare: (PDFDocument) throws -> Void = { _ in }) throws -> (GlassineDocument, URL) {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glassine-author-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Reading.pdf")
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        for text in ["First passage to remember.", "Another page of useful material."] {
            context.beginPDFPage(nil)
            let string = NSAttributedString(string: text, attributes: [
                .font: CTFontCreateWithName("Helvetica" as CFString, 16, nil)])
            CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(string),
                CFRange(location: 0, length: 0), CGPath(rect: box.insetBy(dx: 48, dy: 48), transform: nil), nil), context)
            context.endPDFPage()
        }
        context.closePDF()
        let pdf = try #require(PDFDocument(data: data as Data))
        try prepare(pdf)
        try #require(pdf.dataRepresentation()).write(to: url)
        let doc = try GlassineDocument(contentsOf: url, ofType: UTType.pdf.identifier)
        doc.undoManager?.groupsByEvent = false
        return (doc, folder)
    }

    static func edit(_ doc: GlassineDocument, _ action: () throws -> Void) rethrows {
        doc.undoManager?.beginUndoGrouping()
        defer { doc.undoManager?.endUndoGrouping() }
        try action()
    }

    static func flush(_ doc: GlassineDocument) async -> Error? {
        await withCheckedContinuation { continuation in doc.flushHighlights { continuation.resume(returning: $0) } }
    }

    /// `/T` of every annotation, page by page, read through CoreGraphics.
    static func storedAuthors(_ data: Data) throws -> [String?] {
        let file = try #require(CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init))
        var authors: [String?] = []
        for number in 1...file.numberOfPages {
            var list: CGPDFArrayRef?
            guard let page = file.page(at: number)?.dictionary,
                  CGPDFDictionaryGetArray(page, "Annots", &list), let list else { continue }
            for index in 0..<CGPDFArrayGetCount(list) {
                var entry: CGPDFDictionaryRef?
                var text: CGPDFStringRef?
                if CGPDFArrayGetDictionary(list, index, &entry), let entry,
                   CGPDFDictionaryGetString(entry, "T", &text), let text {
                    authors.append(CGPDFStringCopyTextString(text) as String?)
                } else {
                    authors.append(nil)
                }
            }
        }
        return authors
    }

    static func storedAuthors(_ doc: GlassineDocument) throws -> [String?] {
        try storedAuthors(doc.data(ofType: UTType.pdf.identifier))
    }
}

extension MacAppTests {
    @Suite("Author names on new highlights", .serialized) @MainActor
    struct AnnotationAuthorTests {
        private typealias Fixture = AuthorFixture

        @Test("Every highlight command writes the chosen name, or none",
              arguments: [AnnotationAuthor.name("Sample Reader"), .noName, .notAsked])
        func everyCommand(author: AnnotationAuthor) async throws {
            try await Fixture.withIsolatedPrefs {
                Prefs.annotationAuthor = author
                let (doc, folder) = try Fixture.document()
                defer { doc.close(); try? FileManager.default.removeItem(at: folder) }
                let view = ReaderPDFView()
                view.document = doc.pdf
                view.highlightDocument = doc
                var reported = 0
                view.onHighlightsAdded = { reported += $0.count }
                // Edit ▸ Highlight and each Highlight in color, over both pages.
                for color in HighlightColor.allCases {
                    view.setCurrentSelection(doc.pdf?.selectionForEntireDocument, animate: false)
                    let item = NSMenuItem()
                    item.tag = color.rawValue
                    Fixture.edit(doc) { view.highlightSelection(item) }
                }
                // A context-menu color button.
                view.setCurrentSelection(doc.pdf?.findString("First passage", withOptions: []).first, animate: false)
                let stack = try #require(view.makeHighlightMenuItem(annotation: nil).view?.subviews
                    .compactMap { $0 as? NSStackView }.first)
                let swatch = try #require(stack.views.compactMap { $0 as? HighlightColorButton }.first)
                Fixture.edit(doc) { swatch.performClick(nil) }
                #expect(reported == 9)

                // A note, a new color, and undo and redo do not touch it.
                let first = try #require(doc.savedHighlights.first?.annotation)
                Fixture.edit(doc) { #expect(doc.setHighlightNote(first, text: "A note")) }
                Fixture.edit(doc) { doc.recolorHighlight(first, color: .red) }
                Fixture.edit(doc) { doc.removeHighlight(first) }
                doc.undoManager?.undo()
                #expect(try Fixture.storedAuthors(doc) == Array(repeating: author.name, count: 9))
            }
        }

        @Test("Someone else's highlight keeps its author through notes, colors, deletion and undo")
        func foreignAuthor() async throws {
            try await Fixture.withIsolatedPrefs {
                Prefs.annotationAuthor = .name("Sample Reader")
                let (doc, folder) = try Fixture.document { pdf in
                    let old = PDFAnnotation(bounds: CGRect(x: 48, y: 700, width: 120, height: 18),
                                            forType: .highlight, withProperties: nil)
                    old.userName = "Other Person"
                    pdf.page(at: 0)?.addAnnotation(old)
                }
                defer { doc.close(); try? FileManager.default.removeItem(at: folder) }
                let old = try #require(doc.savedHighlights.first?.annotation)
                Fixture.edit(doc) { #expect(doc.setHighlightNote(old, text: "My reply")) }
                Fixture.edit(doc) { doc.recolorHighlight(old, color: HighlightColor.blue.color) }
                Fixture.edit(doc) { doc.removeHighlight(old) }
                doc.undoManager?.undo()
                #expect(try Fixture.storedAuthors(doc) == ["Other Person"])
                let selection = try #require(doc.pdf?.findString("Another page", withOptions: []).first)
                Fixture.edit(doc) { doc.addHighlight(selection: selection, color: .green) }
                #expect(try Fixture.storedAuthors(doc) == ["Other Person", "Sample Reader"])
            }
        }

        @Test("What each answer stores, and when the question is put")
        func question() {
            #expect(AuthorQuestion.Answer.addName(" Sample Reader ").author == .name("Sample Reader"))
            #expect(AuthorQuestion.Answer.addName("  ").author == .noName)
            #expect(AuthorQuestion.Answer.noName.author == .noName)
            #expect(AuthorQuestion.Answer.dismissed.author == nil)
            var question = AuthorQuestion()
            #expect(question.shouldAsk(author: .notAsked))
            #expect(!question.shouldAsk(author: .noName))
            #expect(!question.shouldAsk(author: .name("Sample Reader")))
            question.markAsked()
            #expect(!question.shouldAsk(author: .notAsked))
        }

        @Test("The prompt is off until the app launches, asks in one window, and once after Escape")
        func promptOnce() async throws {
            try await Fixture.withIsolatedPrefs {
                #expect(!AuthorPrompt.shared.isEnabled)
                let (doc, folder) = try Fixture.document()
                defer { doc.close(); try? FileManager.default.removeItem(at: folder) }
                let window = NSWindow(), other = NSWindow()
                let prompt = AuthorPrompt()
                var asked: [NSWindow] = []
                var reply: ((AuthorQuestion.Answer) -> Void)?
                prompt.ask = { asked.append($0); reply = $1 }
                prompt.put([], in: doc, window: window)
                #expect(asked.isEmpty)
                prompt.isEnabled = true
                prompt.put([], in: doc, window: window)
                prompt.put([], in: doc, window: other)
                #expect(asked == [window])
                reply?(.dismissed)
                #expect(Prefs.annotationAuthor == .notAsked)
                prompt.put([], in: doc, window: window)
                #expect(asked.count == 1)

                // A later session asks again; an answer ends it for good.
                for answered in [false, true] {
                    let next = AuthorPrompt()
                    next.isEnabled = true
                    next.ask = { asked.append($0); $1(.noName) }
                    next.put([], in: doc, window: window)
                    #expect(asked.count == 2, "answered: \(answered)")
                    #expect(Prefs.annotationAuthor == .noName)
                }
            }
        }

        @Test("A chosen name reaches the first highlight, already saved or not, without an undo step")
        func stampAfterAnswer() async throws {
            try await Fixture.withIsolatedPrefs {
                let (doc, folder) = try Fixture.document()
                defer { doc.close(); try? FileManager.default.removeItem(at: folder) }
                let url = try #require(doc.fileURL)
                let selection = try #require(doc.pdf?.selectionForEntireDocument)
                Fixture.edit(doc) { doc.addHighlight(selection: selection, color: .yellow) }
                let made = doc.savedHighlights.map(\.annotation)
                // The pause ran out while the question was on screen.
                #expect(await Fixture.flush(doc) == nil)
                #expect(try Fixture.storedAuthors(Data(contentsOf: url)) == [nil, nil])

                let prompt = AuthorPrompt()
                prompt.isEnabled = true
                prompt.ask = { $1(.addName("Sample Reader")) }
                prompt.put(made, in: doc, window: NSWindow())
                #expect(Prefs.annotationAuthor == .name("Sample Reader"))
                #expect(await Fixture.flush(doc) == nil)
                #expect(try Fixture.storedAuthors(Data(contentsOf: url)) == ["Sample Reader", "Sample Reader"])
                #expect(!doc.isDocumentEdited)

                // One undo takes the highlight away, and counts as unsaved.
                doc.undoManager?.undo()
                #expect(doc.savedHighlights.isEmpty && doc.isDocumentEdited)
                #expect(doc.undoManager?.canUndo == false)
                #expect(await Fixture.flush(doc) == nil)
                #expect(try Fixture.storedAuthors(Data(contentsOf: url)) == [])
                doc.undoManager?.redo()
                #expect(try Fixture.storedAuthors(doc) == ["Sample Reader", "Sample Reader"])
            }
        }

        @Test("The sheet's wording, buttons and Escape")
        func sheet() {
            _ = NSApplication.shared
            #expect(AuthorSheet.heading == "Add your name to highlights and notes?")
            let sheet = AuthorSheet(suggestedName: "Sample Reader")
            #expect(sheet.nameField.stringValue == "Sample Reader" && sheet.nameField.isEditable)
            #expect(sheet.answer == .dismissed)
            #expect(sheet.addButton.keyEquivalent == "\r")
            sheet.nameField.stringValue = "S. Reader"
            sheet.addButton.performClick(nil)
            #expect(sheet.answer == .addName("S. Reader"))
            sheet.declineButton.performClick(nil)
            #expect(sheet.answer == .noName)
            #expect(sheet.control(sheet.nameField, textView: NSTextView(),
                                  doCommandBy: #selector(NSResponder.cancelOperation(_:))))
            #expect(sheet.answer == .dismissed)
        }

        @Test("The Settings field shows and stores the name, and opening it is not an answer")
        func settingsField() async throws {
            try await Fixture.withIsolatedPrefs {
                _ = NSApplication.shared
                let settings = SettingsWindowController()
                #expect(settings.authorField.stringValue.isEmpty)
                #expect(Prefs.annotationAuthor == .notAsked)
                @MainActor func type(_ text: String) {
                    settings.authorField.stringValue = text
                    settings.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
                }
                type("Sample Reader ")
                #expect(Prefs.annotationAuthor == .name("Sample Reader"))
                type("")
                #expect(Prefs.annotationAuthor == .noName)
                // An answer given in the sheet shows up here.
                Prefs.annotationAuthor = .name("Other Person")
                #expect(settings.authorField.stringValue == "Other Person")
            }
        }
    }
}
