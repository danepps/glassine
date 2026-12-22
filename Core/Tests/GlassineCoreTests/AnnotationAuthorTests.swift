import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import GlassineCore

@Suite("Annotation author")
struct AnnotationAuthorTests {
    private func blankPDF() throws -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 300)
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return try #require(PDFDocument(data: data as Data))
    }

    private func annotation(_ type: PDFAnnotationSubtype = .highlight) -> PDFAnnotation {
        PDFAnnotation(bounds: CGRect(x: 20, y: 20, width: 80, height: 16), forType: type, withProperties: nil)
    }

    /// `/T` of each annotation on page one as the file has it, read through
    /// CoreGraphics so nothing PDFKit fills in can hide a missing entry.
    private func storedAuthors(_ data: Data) throws -> [String?] {
        let file = try #require(CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init))
        let page = try #require(file.page(at: 1)?.dictionary)
        var list: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(page, "Annots", &list), let list else { return [] }
        return (0..<CGPDFArrayGetCount(list)).map { index in
            var entry: CGPDFDictionaryRef?
            var text: CGPDFStringRef?
            guard CGPDFArrayGetDictionary(list, index, &entry), let entry,
                  CGPDFDictionaryGetString(entry, "T", &text), let text else { return nil }
            return CGPDFStringCopyTextString(text) as String?
        }
    }

    @Test("A blank answer means no name; anything else is trimmed and kept")
    func answers() {
        #expect(AnnotationAuthor(answer: "") == .noName)
        #expect(AnnotationAuthor(answer: " \n\t") == .noName)
        #expect(AnnotationAuthor(answer: "  Sample Reader ") == .name("Sample Reader"))
        #expect(AnnotationAuthor.name("Sample Reader").name == "Sample Reader")
        #expect(AnnotationAuthor.noName.name == nil && AnnotationAuthor.notAsked.name == nil)
    }

    @Test("The saved file has the chosen name, or no author entry at all",
          arguments: [AnnotationAuthor.name("Sample Reader"), .noName, .notAsked],
          [PDFAnnotationSubtype.highlight, .underline, .strikeOut, .text])
    func stamping(author: AnnotationAuthor, type: PDFAnnotationSubtype) throws {
        let pdf = try blankPDF()
        let made = annotation(type)
        author.stamp(made)
        try #require(pdf.page(at: 0)).addAnnotation(made)
        let data = try #require(pdf.dataRepresentation())
        #expect(try storedAuthors(data) == [author.name])
        #expect(PDFDocument(data: data)?.page(at: 0)?.annotations.first?.userName == author.name)
        if author.name == nil { #expect(data.range(of: Data("/T (".utf8)) == nil) }
    }

    @Test("Adding an annotation leaves the authors already in the file alone")
    func existingAuthors() throws {
        let pdf = try blankPDF()
        let page = try #require(pdf.page(at: 0))
        for author in [AnnotationAuthor.name("Other Person"), .noName] {
            let old = annotation()
            author.stamp(old)
            page.addAnnotation(old)
        }
        let saved = try #require(pdf.dataRepresentation())
        let reopened = try #require(PDFDocument(data: saved))
        let new = annotation()
        AnnotationAuthor.name("Sample Reader").stamp(new)
        try #require(reopened.page(at: 0)).addAnnotation(new)
        let resaved = try #require(reopened.dataRepresentation())
        #expect(try storedAuthors(resaved) == ["Other Person", nil, "Sample Reader"])
    }
}
