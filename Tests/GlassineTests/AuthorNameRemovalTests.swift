import AppKit
import GlassineCore
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import Glassine

extension MacAppTests {
    @Suite("Removing author names", .serialized) @MainActor
    struct AuthorNameRemovalTests {
        private typealias Fixture = AuthorFixture

        /// Annotations as several programs write them: replies, pop-ups, locked
        /// shapes, blank and missing authors, and a form field named in `/T`.
        private static let annotations = [
            "/Subtype /Highlight /Rect [50 700 150 720] /QuadPoints [50 720 150 720 50 700 150 700] /C [1 0.8 0] /CA 0.5 /T (Sample Reader) /Contents (one) /M (D:20260102030405Z) /CreationDate (D:20260101000000Z) /F 4 /NM (hl-1) /Subj (Highlight)",
            "/Subtype /Text /Rect [200 700 220 720] /T (Other Person) /Contents (a note) /F 28 /Name /Comment /C [1 0 0] /M (D:20260102030405Z) /Popup 6 0 R",
            "/Subtype /Popup /Rect [300 600 450 700] /T (Other Person) /Parent 5 0 R /Open false",
            "/Subtype /Text /Rect [200 650 220 670] /T (Zo\\353 Example) /Contents (a reply) /IRT 5 0 R /RT /R /F 30",
            "/Subtype /Caret /Rect [100 500 110 510] /T (Other Person) /Contents (insert) /F 4",
            "/Subtype /Stamp /Rect [100 400 200 450] /T (Other Person) /Name /Draft /F 4",
            "/Subtype /Underline /Rect [50 600 150 620] /QuadPoints [50 620 150 620 50 600 150 600] /C [0 1 0] /F 4",
            "/Subtype /StrikeOut /Rect [50 550 150 570] /QuadPoints [50 570 150 570 50 550 150 550] /C [1 0 0] /T () /F 4",
            "/Subtype /Square /Rect [50 200 100 250] /T (Locked Author) /C [0 0 1] /F 196",
            "/Subtype /Link /Rect [1 1 20 20] /A << /S /URI /URI (https://example.com) >>",
            "/Subtype /Widget /FT /Tx /T (surname) /V (Value) /Rect [50 300 200 320] /F 4"
        ]
        private static let authors: [String?] = ["Sample Reader", "Other Person", "Other Person", "Zoë Example",
            "Other Person", "Other Person", nil, "", "Locked Author", nil, "surname"]
        private static let cleared: [String?] = Array(repeating: nil, count: 10) + ["surname"]

        private func mixed(_ annotations: [String] = annotations) throws -> (GlassineDocument, URL) {
            _ = NSApplication.shared
            let first = 4
            let list = annotations.indices.map { "\($0 + first) 0 R" }.joined(separator: " ")
            let fields = annotations.indices.filter { annotations[$0].contains("/Widget") }
                .map { "\($0 + first) 0 R" }.joined(separator: " ")
            let info = first + annotations.count
            let objects = ["<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [\(fields)] >> >>",
                           "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
                           "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [\(list)] >>"]
                + annotations.map { "<< /Type /Annot \($0) >>" } + ["<< /Author (Document Author) >>"]
            var bytes = Data("%PDF-1.7\n".utf8)
            var offsets: [Int] = []
            for (index, object) in objects.enumerated() {
                offsets.append(bytes.count)
                bytes.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
            }
            let xref = bytes.count
            bytes.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
            for offset in offsets { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
            bytes.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info \(info) 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glassine-names-\(UUID())")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("Mixed.pdf")
            try bytes.write(to: url)
            let doc = try GlassineDocument(contentsOf: url, ofType: UTType.pdf.identifier)
            doc.undoManager?.groupsByEvent = false
            return (doc, folder)
        }

        /// Everything but `/T` in each annotation, as text. Links between
        /// annotations are noted without being followed.
        private func contents(_ data: Data) throws -> [String] {
            let file = try #require(CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init))
            let page = try #require(file.page(at: 1)?.dictionary)
            var list: CGPDFArrayRef?
            try #require(CGPDFDictionaryGetArray(page, "Annots", &list))
            let found = try #require(list)
            func text(_ object: CGPDFObjectRef) -> String {
                switch CGPDFObjectGetType(object) {
                case .boolean:
                    var value: CGPDFBoolean = 0
                    CGPDFObjectGetValue(object, .boolean, &value)
                    return "\(value)"
                case .integer:
                    var value: CGPDFInteger = 0
                    CGPDFObjectGetValue(object, .integer, &value)
                    return "\(value)"
                case .real:
                    var value: CGPDFReal = 0
                    CGPDFObjectGetValue(object, .real, &value)
                    return "\(value)"
                case .name:
                    var value: UnsafePointer<CChar>?
                    CGPDFObjectGetValue(object, .name, &value)
                    return value.map { "/" + String(cString: $0) } ?? ""
                case .string:
                    var value: CGPDFStringRef?
                    CGPDFObjectGetValue(object, .string, &value)
                    return "(\(value.flatMap { CGPDFStringCopyTextString($0) as String? } ?? ""))"
                case .array:
                    var value: CGPDFArrayRef?
                    CGPDFObjectGetValue(object, .array, &value)
                    guard let value else { return "" }
                    return "[" + (0..<CGPDFArrayGetCount(value)).map { index in
                        var item: CGPDFObjectRef?
                        CGPDFArrayGetObject(value, index, &item)
                        return item.map(text) ?? ""
                    }.joined(separator: " ") + "]"
                case .dictionary:
                    var value: CGPDFDictionaryRef?
                    CGPDFObjectGetValue(object, .dictionary, &value)
                    return value.map { entries($0, skipping: []) } ?? ""
                default: return "stream"
                }
            }
            func entries(_ dictionary: CGPDFDictionaryRef, skipping: Set<String>) -> String {
                var parts: [String] = []
                CGPDFDictionaryApplyBlock(dictionary, { key, object, _ in
                    let name = String(cString: key)
                    if ["P", "Parent", "Popup", "IRT"].contains(name) { parts.append(name) }
                    else if !skipping.contains(name) { parts.append("\(name)=\(text(object))") }
                    return true
                }, nil)
                return parts.sorted().joined(separator: " ")
            }
            return (0..<CGPDFArrayGetCount(found)).map { index in
                var entry: CGPDFDictionaryRef?
                CGPDFArrayGetDictionary(found, index, &entry)
                return entry.map { entries($0, skipping: ["T"]) } ?? ""
            }
        }

        @Test("Every author goes and nothing else changes; undo and redo are exact, on disk too")
        func clearing() async throws {
            let (doc, folder) = try mixed()
            defer { doc.close(); try? FileManager.default.removeItem(at: folder) }
            let url = try #require(doc.fileURL)
            let before = try doc.data(ofType: UTType.pdf.identifier)
            #expect(try Fixture.storedAuthors(before) == Self.authors)
            // The pop-up belongs to a note already counted, and the field and
            // the blank entry name nobody.
            #expect(doc.authorNameCount == 6)

            Fixture.edit(doc) { doc.clearAuthorNames() }
            #expect(doc.isDocumentEdited && doc.undoManager?.undoActionName == "Remove Author Names")
            #expect(doc.authorNameCount == 0 && !doc.hasAuthorNames)
            #expect(await Fixture.flush(doc) == nil)
            let saved = try Data(contentsOf: url)
            #expect(try Fixture.storedAuthors(saved) == Self.cleared)
            #expect(try contents(saved) == contents(before))
            #expect(PDFDocument(data: saved)?.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String
                == "Document Author")

            doc.undoManager?.undo()
            #expect(doc.undoManager?.canUndo == false && doc.isDocumentEdited)
            #expect(await Fixture.flush(doc) == nil)
            let restored = try Data(contentsOf: url)
            #expect(try Fixture.storedAuthors(restored) == Self.authors)
            #expect(try contents(restored) == contents(before))
            doc.undoManager?.redo()
            #expect(try Fixture.storedAuthors(doc) == Self.cleared)
        }

        @Test("The command is off with no names, for Markdown, and for PDFs that are read-only")
        func validation() throws {
            let item = NSMenuItem(title: "", action: #selector(GlassineDocument.removeAuthorNames(_:)), keyEquivalent: "")
            let (doc, folder) = try mixed()
            defer { doc.close(); try? FileManager.default.removeItem(at: folder) }
            #expect(doc.validateUserInterfaceItem(item))
            Fixture.edit(doc) { doc.clearAuthorNames() }
            #expect(!doc.validateUserInterfaceItem(item))
            doc.undoManager?.undo()
            #expect(doc.validateUserInterfaceItem(item))

            // Only a missing author, a blank one, and a field's name.
            let (unnamed, unnamedFolder) = try mixed([6, 7, 10].map { Self.annotations[$0] })
            defer { unnamed.close(); try? FileManager.default.removeItem(at: unnamedFolder) }
            #expect(unnamed.authorNameCount == 0 && !unnamed.validateUserInterfaceItem(item))

            let (signed, signedFolder) = try mixed(Self.annotations.dropLast()
                + ["/Subtype /Widget /FT /Sig /T (signature) /Rect [0 0 10 10]"])
            defer { signed.close(); try? FileManager.default.removeItem(at: signedFolder) }
            #expect(signed.hasAuthorNames && !signed.validateUserInterfaceItem(item))
            signed.clearAuthorNames()
            #expect(signed.authorNameCount == 6)

            let locked = folder.appendingPathComponent("Encrypted.pdf")
            try #require(doc.pdf?.write(to: locked, withOptions: [.ownerPasswordOption: "owner", .userPasswordOption: "reader"]))
            let encrypted = try GlassineDocument(contentsOf: locked, ofType: UTType.pdf.identifier)
            defer { encrypted.close() }
            #expect(!encrypted.validateUserInterfaceItem(item))
            #expect(encrypted.pdf?.unlock(withPassword: "owner") == true)
            #expect(encrypted.hasAuthorNames && !encrypted.validateUserInterfaceItem(item))

            let notes = folder.appendingPathComponent("Notes.md")
            try "# Notes".write(to: notes, atomically: true, encoding: .utf8)
            let markdown = try GlassineDocument(contentsOf: notes, ofType: GlassineDocument.markdownType.identifier)
            defer { markdown.close() }
            #expect(!markdown.validateUserInterfaceItem(item))
        }

        @Test("A competing revision cannot silently reverse Remove Author Names on save")
        func reviewNameRemovalConflict() async throws {
            let (doc, folder) = try mixed()
            defer { doc.close(); try? FileManager.default.removeItem(at: folder) }
            let url = try #require(doc.fileURL)
            var replacement = try Data(contentsOf: url)
            // A different file length with the same annotations and authors.
            replacement.append(contentsOf: [0x0a, 0x0a])
            var warnings = 0
            doc.lostHighlightsHandler = { markdown, count in
                warnings += 1
                #expect(markdown.isEmpty && count == 0)
            }
            Fixture.edit(doc) { doc.clearAuthorNames() }
            try #require(doc.isDocumentEdited && !doc.hasAuthorNames)
            try replacement.write(to: url, options: .atomic)
            let error = await Fixture.flush(doc)
            #expect(try Data(contentsOf: url) == replacement)
            #expect((error as? GlassineDocument.PDFSaveConflict) == .replaced)
            #expect(warnings == 1)
            #expect(!doc.isDocumentEdited && doc.hasAuthorNames)
        }

        @Test("New highlights, named or not, keep the menu item current")
        func cacheFollowsEdits() async throws {
            try await Fixture.withIsolatedPrefs {
                let (doc, folder) = try Fixture.document()
                defer { doc.close(); try? FileManager.default.removeItem(at: folder) }
                let selection = try #require(doc.pdf?.findString("First passage", withOptions: []).first)
                Fixture.edit(doc) { doc.addHighlight(selection: selection, color: .yellow) }
                #expect(!doc.hasAuthorNames)
                doc.stampAuthor(.name("Sample Reader"), on: doc.savedHighlights.map(\.annotation))
                #expect(doc.hasAuthorNames && doc.authorNameCount == 1)
                doc.undoManager?.undo()
                #expect(!doc.hasAuthorNames)
            }
        }

        @Test("The confirmation states the number")
        func wording() {
            #expect(GlassineDocument.authorRemovalQuestion(count: 1)
                == "Remove the author name from 1 highlight or note in this document?")
            #expect(GlassineDocument.authorRemovalQuestion(count: 12)
                == "Remove the author name from 12 highlights and notes in this document?")
        }
    }
}
