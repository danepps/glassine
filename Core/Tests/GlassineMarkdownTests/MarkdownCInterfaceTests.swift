import Foundation
import GlassineMarkdownC
import Testing
@testable import GlassineMarkdown

@Suite("Provisional Markdown C interface")
struct MarkdownCInterfaceTests {
    private struct Response: Decodable {
        struct Heading: Decodable, Equatable {
            let level: Int
            let text: String
            let ordinal: Int
        }

        let html: String?
        let headings: [Heading]?
        let stats: [String: Int]?
        let error: String?
    }

    private func read(_ pointer: UnsafeMutablePointer<CChar>) throws -> Response {
        defer { glassine_markdown_free(pointer) }
        let json = try #require(String(validatingCString: pointer))
        return try JSONDecoder().decode(Response.self, from: Data(json.utf8))
    }

    private func render(_ markdown: String, _ options: String = "{}") throws -> Response {
        // A trailing invalid byte in each buffer catches reads beyond the
        // supplied lengths and gives empty Markdown a non-null pointer.
        let text = Array(markdown.utf8) + [0xff]
        let json = Array(options.utf8) + [0xff]
        return try read(glassine_markdown_render(text, text.count - 1, json, json.count - 1))
    }

    @Test("Version, reader HTML, heading order and word count match the Swift renderer")
    func reader() throws {
        #expect(glassine_markdown_version() == 1)
        let source = "# Café\n\n## Two *words*\n\nSome text.[^n]\n\n[^n]: A note."
        let response = try render(source, """
        {"styleID":"ink","bodySize":14,"layout":"continuous","output":"reader","title":"A & B"}
        """)
        let body = MarkdownHTML.body(fromMarkdown: source, baseDirectory: nil)
        let styling = MarkdownStyling(styleID: "ink", css: MarkdownHTML.builtInStyle("ink"),
                                      size: 14, layout: .continuous)
        let expected = MarkdownHTML.page(body: body.html, title: "A & B", styling: styling)
        let html = try #require(response.html)
        #expect(html.utf8.elementsEqual(expected.utf8))
        #expect(response.headings == [
            Response.Heading(level: 1, text: "Café", ordinal: 0),
            Response.Heading(level: 2, text: "Two words", ordinal: 1)
        ])
        #expect(response.stats == ["words": 7])
        #expect(response.error == nil)
    }

    @Test("Preview uses custom CSS, fragment anchors and passive content")
    func preview() throws {
        let response = try render("# Heading\n\n[Open](other.md)", """
        {"css":"p { color: green }","bodySize":13,"layout":"pages","output":"preview"}
        """)
        let html = try #require(response.html)
        #expect(html.contains("<h1 id=\"heading\">Heading</h1>"))
        #expect(!html.contains("glassine-outline://"))
        #expect(!html.contains("href=\"other.md\""))
        #expect(html.contains("p { color: green }"))
        #expect(html.contains("--body-size: 13pt"))
        #expect(html.contains("margin-bottom: -72pt"))
        #expect(response.error == nil)
    }

    @Test("Local images require a base directory")
    func images() throws {
        let folder = TempDirectory()
        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0, 1])
        folder.write(bytes, to: "image.png")
        let source = "![Figure](image.png)"
        let options = try JSONEncoder().encode(["baseDirectory": folder.url.path])
        let local = try render(source, String(decoding: options, as: UTF8.self))
        let remote = try render(source)
        let uri = "data:image/png;base64," + bytes.base64EncodedString()
        #expect(local.html?.contains(uri) == true)
        #expect(remote.html?.contains("src=\"image.png\"") == true)
    }

    @Test("Results are independently owned, including an empty document")
    func lifetime() throws {
        glassine_markdown_free(nil)
        let text = Array("Hello".utf8)
        let json = Array("{}".utf8)
        let first = glassine_markdown_render(text, text.count, json, json.count)
        let second = glassine_markdown_render(text, 0, json, json.count)
        #expect(first != second)
        let empty = try read(second)
        let result = try read(first)
        #expect(empty.headings == [])
        #expect(empty.stats == ["words": 0])
        #expect(result.stats == ["words": 1])
        #expect(result.html?.contains("<p>Hello</p>") == true)
    }

    @Test("Missing buffers, invalid lengths and invalid UTF-8 return JSON errors")
    func invalidBuffers() throws {
        let json = Array("{}".utf8)
        let invalid: [UInt8] = [0xc3, 0x28]
        for pointer in [
            glassine_markdown_render(nil, 1, json, json.count),
            glassine_markdown_render(json, json.count, nil, 0),
            glassine_markdown_render(json, -1, json, json.count),
            glassine_markdown_render(json, json.count, json, -1),
            glassine_markdown_render(json, json.count, json, 0),
            glassine_markdown_render(invalid, invalid.count, json, json.count),
            glassine_markdown_render(json, json.count, invalid, invalid.count)
        ] {
            let response = try read(pointer)
            #expect(response.error?.isEmpty == false)
            #expect(response.html == nil)
        }
    }

    @Test("Malformed options and unsupported values return errors without a partial page")
    func invalidOptions() throws {
        for options in ["{", "null", "[]", #"{"bodySize":0}"#, #"{"bodySize":"large"}"#,
                        #"{"output":"unknown"}"#, #"{"layout":"uniform"}"#,
                        #"{"styleID":"custom:Paper"}"#, #"{"styleID":"ink","css":"p {}"}"#,
                        #"{"baseDirectory":"\u0000"}"#] {
            let response = try render("Text", options)
            #expect(response.error?.isEmpty == false)
            #expect(response.html == nil)
            #expect(response.headings == nil)
            #expect(response.stats == nil)
        }
    }
}
