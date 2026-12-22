import Foundation
import Testing

@testable import GlassineMarkdown

/// An image source that is an address, however broken, is never looked up as a
/// file. Foundation stops the process when a malformed http(s) address is made
/// a file URL, so with old code some of these do not fail but crash the run
/// (in a process linked against an SDK before macOS 26).
@Suite("Image addresses that are not file paths")
struct MarkdownImageAddressTests {
    static let sources: [(name: String, source: String)] = [
        ("malformed https", "https://exa%ZZmple.com/r.png"),
        ("malformed http", "http://exa%ZZmple.com/r.png"),
        ("unclosed bracket host", "https://[x/r.png"),
        ("space in the host", "https://exa mple.com/r.png"),
        ("bad port", "http://h:p/r.png"),
        ("scheme in capitals", "HTTPS://exa%ZZmple.com/r.png"),
        ("well-formed", "https://example.com/r.png"),
        ("empty", ""),
        ("only a scheme", "http:"),
        ("only a scheme and slashes", "https://"),
        ("another scheme", "ftp://[x/r.png"),
        ("file with a host", "file://host/r.png"),
        ("file with a malformed host", "file://[x/r.png"),
        ("file with nothing", "file:"),
        ("percent-encoded colon", "https%3A//[x/r.png"),
        ("percent-encoded scheme", "%68ttps%3A%2F%2Fexa%25ZZmple.com/r.png"),
        ("space before the scheme", "%20https://exa%25ZZmple.com/r.png"),
        ("control character in the host", "https://a\u{1}b/r.png"),
        ("control characters in a path", "a\u{1}\tb.png"),
        ("encoded line break in the host", "https%3A//a%0Ab/r.png"),
        ("NUL in the host", "https%3A//a%00b/r.png"),
        ("NUL in a path", "a%00b.png"),
        ("NUL first in a path", "%00b.png"),
        // Either side of the longest path Windows allows, 32,767 characters:
        // Foundation there stops the process on a longer one.
        ("path under the Windows limit", String(repeating: "a", count: 31_000) + ".png"),
        ("path at the Windows limit", String(repeating: "a", count: 32_700) + ".png"),
        ("path over the Windows limit", String(repeating: "a", count: 33_000) + ".png"),
        ("very long address", "https://[" + String(repeating: "a", count: 200_000)),
        ("very long path", String(repeating: "a", count: 200_000) + ".png"),
        ("protocol-relative", "//[x/r.png")
    ]

    @Test("Left as they are, with a folder and without, in the body and in a note",
          arguments: sources.map(\.name))
    func leftAlone(name: String) throws {
        let source = try #require(Self.sources.first { $0.name == name }?.source)
        let folder = TempDirectory()
        let image = "![a](<\(source)>)"
        for base in [nil, folder.url] {
            let pdf = MarkdownHTML.body(fromMarkdown: image, baseDirectory: base).html
            #expect(pdf == (source.isEmpty ? "<p><img /></p>\n" : "<p><img src=\"\(source)\" /></p>\n"))
            let preview = MarkdownHTML.body(fromMarkdown: image, baseDirectory: base, output: .preview).html
            #expect(preview == "<p>[a]</p>\n")

            let note = "Text.[^n]\n\n[^n]: See \(image)"
            #expect(MarkdownHTML.body(fromMarkdown: note, baseDirectory: base).html
                .contains(source.isEmpty ? "See <img />" : "See <img src=\"\(source)\" />"))
            #expect(MarkdownHTML.body(fromMarkdown: note, baseDirectory: base, output: .preview).html
                .contains("See [a]"))
            // A link's destination is never made a file URL.
            let link = "[a](<\(source)>)"
            #expect(MarkdownHTML.body(fromMarkdown: link, baseDirectory: base).html.contains(">a</a>"))
            #expect(MarkdownHTML.body(fromMarkdown: link, baseDirectory: base, output: .preview).html
                .contains(">a</a>"))
        }
    }

    // Windows allows no colon in a file name, and refuses one in a source.
    #if !os(Windows)
    @Test("A file at the path an address would be misread as is not used, and a real colon still is")
    func addressIsNotLookedUp() throws {
        let folder = TempDirectory()
        let decoy = folder.url.appendingPathComponent("https:/exa%ZZmple.com", isDirectory: true)
        try FileManager.default.createDirectory(at: decoy, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: decoy.appendingPathComponent("r.png"))
        try Data([1, 2, 3]).write(to: folder.url.appendingPathComponent("fig:1.png"))
        func html(_ source: String) -> String {
            MarkdownHTML.body(fromMarkdown: "![a](<\(source)>)", baseDirectory: folder.url).html
        }
        #expect(!html("https://exa%ZZmple.com/r.png").contains("data:"))
        #expect(!html("https%3A//exa%25ZZmple.com/r.png").contains("data:"))
        #expect(html("fig%3A1.png").contains("data:image/png;base64,AQID"))
    }
    #endif
}
