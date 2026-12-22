import Foundation
import Testing
@testable import GlassineCore

/// The document model and the PDF fixtures need the Apple reader target.
@Suite("Markdown document and PDF integration")
struct MarkdownIntegrationTests {
    @Test("Identical Markdown beside a different local image hashes differently")
    func contentHashCoversLocalImages() throws {
        // Two valid 1×1 PNGs, one red and one blue.
        let red = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"))
        let blue = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYPgPAAEDAQAIicLsAAAAAElFTkSuQmCC"))
        let markdown = Data("![Chart](chart.png)\n".utf8)
        let first = TempDirectory()
        let second = TempDirectory()
        first.write(red, to: "chart.png")
        second.write(blue, to: "chart.png")
        let firstMemo = first.write(markdown, to: "memo.md")
        let secondMemo = second.write(markdown, to: "memo.md")

        let a = try MarkdownDocumentModel.content(of: markdown, url: firstMemo)
        let b = try MarkdownDocumentModel.content(of: markdown, url: secondMemo)
        #expect(a.html.contains("data:image/png;base64,"))
        #expect(a.html != b.html)
        // Same source bytes, different figure: a reload must not be dropped.
        #expect(a.hash != b.hash)

        let again = try MarkdownDocumentModel.content(of: markdown, url: firstMemo)
        #expect(again.hash == a.hash)
    }

    private func render(_ text: String, folder: TempDirectory, name: String = "Preview.md") throws -> String {
        let url = folder.write(Data(text.utf8), to: name)
        return String(decoding: try MarkdownPreview.html(for: url), as: UTF8.self)
    }

    @Test("Local and embedded PDF figures survive in preview bodies and footnotes")
    func pdfFigures() throws {
        let folder = TempDirectory()
        let pdf = makeTextPDFData(pages: ["A PDF figure"])
        folder.write(pdf, to: "Figure.pdf")
        let encoded = pdf.base64EncodedString()
        for source in ["Figure.pdf", "data:application/pdf;base64,\(encoded)",
                       "DATA:APPLICATION/PDF;base64,\(encoded)",
                       "data:application/pdf;version=1.3;base64,\(encoded)"] {
            let html = try render("""
            ![Figure](\(source))

            Note.[^note]

            [^note]: ![Footnote figure](\(source))
            """, folder: folder)
            let imageCount = html.components(separatedBy: "<img ").count - 1
            #expect(imageCount == 2)
        }

        // Accept the exact PDF media type, not a prefix that admits other
        // application types or arbitrary HTML documents.
        for mediaType in ["application/pdf-other", "application/pdf+xml", "text/html"] {
            let html = try render("![Unsupported](data:\(mediaType);base64,\(encoded))", folder: folder)
            #expect(!html.contains("<img "))
            #expect(html.contains("[Unsupported]"))
        }
    }

    @Test("PDF figures share the preview image budget with PNGs and footnotes")
    func pdfImageBudget() throws {
        let folder = TempDirectory()
        var pdf = makeTextPDFData(pages: ["A large PDF figure"])
        pdf.append(Data("\n%".utf8))
        pdf.append(Data(repeating: 0x20, count: 5 * 1024 * 1024 - pdf.count))
        folder.write(pdf, to: "Large.pdf")
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jZuoAAAAASUVORK5CYII="))
        folder.write(png, to: "Small.png")
        let html = try render("""
        ![PDF figure](Large.pdf)

        ![PNG figure](Small.png)

        Note.[^note]

        [^note]: ![Over budget](Large.pdf)
        """, folder: folder)
        let pdfCount = html.components(separatedBy: "src=\"data:application/pdf;base64,").count - 1
        let pngCount = html.components(separatedBy: "src=\"data:image/png;base64,").count - 1
        #expect(pdfCount == 1)
        #expect(pngCount == 1)
        #expect(html.contains("[Over budget]"))
    }
}
