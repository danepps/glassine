import AppKit
import GlassineCore
import PDFKit
import Testing
@testable import Glassine

extension MacAppTests {
    @Suite("Joined letters in typeset Markdown", .serialized) @MainActor
    struct JoinedLettersTests {
        /// Uses the app's actual WebKit print path. Run alone with
        /// GLASSINE_RUN_MARKDOWN_PRINT_TEST=1 and WindowServer/WebKit access.
        /// Ink's Iowan Old Style writes ff, ffi and ffl as U+FB00, U+FB03 and
        /// U+FB04; the other styles write letters.
        @Test(.enabled(if: ProcessInfo.processInfo.environment["GLASSINE_RUN_MARKDOWN_PRINT_TEST"] == "1"))
        @MainActor func wordsAreFoundAndCopiedAsLetters() async throws {
            _ = NSApplication.shared
            let words = ["finish", "flight", "offer", "official", "efficient", "difficult", "waffle"]
            let sentence = words.joined(separator: " ")
            let printer = WebKitHTMLPrinter()
            let queue = RenderQueue(printer: printer)
            defer { printer.teardown() }
            for style in MarkdownStyle.builtIns.map(\.id) {
                let styling = MarkdownStyling(styleID: style, css: MarkdownHTML.builtInStyle(style), size: 13, layout: .pages)
                for markdown in [sentence, "*\(sentence)*", "**\(sentence)**", "# \(sentence)"] {
                    let body = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: nil).html
                    let html = MarkdownHTML.page(body: body, title: "Joined letters", styling: styling)
                    let rendered: RenderedMarkdown = try await withCheckedThrowingContinuation { continuation in
                        queue.render(html: html, baseURL: nil, key: "joined-letters", layout: .pages) {
                            continuation.resume(with: $0)
                        }
                    }
                    let pdf = rendered.document
                    for word in words {
                        let hits = pdf.findString(word, withOptions: [.caseInsensitive, .diacriticInsensitive])
                        #expect(hits.count == 1, "\(word) in \(style): \(markdown.prefix(2))")
                    }
                    let all = try #require(pdf.selectionForEntireDocument)
                    // A centred heading that wraps is copied as two paragraphs.
                    let copied = CopyCleanup.text(for: all).replacingOccurrences(of: "\n", with: " ")
                    #expect(copied == sentence, "\(style): \(markdown.prefix(2))")
                }
            }
        }
    }
}
