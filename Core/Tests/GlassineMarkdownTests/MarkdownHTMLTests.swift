import Foundation
import Markdown
import Testing
@testable import GlassineMarkdown

@Suite("MarkdownHTML")
struct MarkdownHTMLTests {

    @Test("YAML front matter is stripped, both terminators")
    func frontMatter() {
        let dashes = "---\ntitle: Memo\nauthor: Dan\n---\n# Heading\n\nBody.\n"
        #expect(MarkdownHTML.stripFrontMatter(dashes) == "# Heading\n\nBody.\n")

        let dots = "---\ntitle: Memo\n...\n# Heading\n"
        #expect(MarkdownHTML.stripFrontMatter(dots) == "# Heading\n")

        // A byte-order mark ahead of the fence still counts as a leading fence.
        #expect(MarkdownHTML.stripFrontMatter("\u{FEFF}---\na: b\n---\nX") == "X")

        // No front matter, and a horizontal rule that only looks like one.
        #expect(MarkdownHTML.stripFrontMatter("# Heading\n\n---\n") == "# Heading\n\n---\n")
        // An unterminated fence is left alone rather than eating the document.
        #expect(MarkdownHTML.stripFrontMatter("---\nnope\n") == "---\nnope\n")
    }

    @Test("Heading numbering matches the anchors in the HTML, in order")
    func headingNumbering() {
        let markdown = """
        # One

        text

        ## Two

        ### Three

        # Four
        """
        let converted = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: nil)

        #expect(converted.headings.map(\.title) == ["One", "Two", "Three", "Four"])
        #expect(converted.headings.map(\.level) == [1, 2, 3, 1])
        #expect(converted.headings.map(\.index) == [0, 1, 2, 3])

        // Every heading's anchor is present, and they appear in document order.
        var searchFrom = converted.html.startIndex
        for heading in converted.headings {
            let anchor = "glassine-outline://\(heading.index)"
            guard let range = converted.html.range(of: anchor, range: searchFrom..<converted.html.endIndex)
            else {
                Issue.record("missing anchor \(anchor)")
                return
            }
            searchFrom = range.upperBound
        }
        #if !os(iOS)
        #expect(converted.html.contains("&#160;</a>One</h1>"))
        #else
        #expect(converted.html.contains("<a class=\"fh\" href=\"glassine-outline://0\">One</a></h1>"))
        #endif
    }

    @Test("A relative image inside the base directory is inlined; one outside is not")
    func imageInlining() {
        let root = TempDirectory()
        let documents = root.url.appendingPathComponent("docs", isDirectory: true)
        try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)

        let inside = documents.appendingPathComponent("logo.png")
        try? Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01]).write(to: inside)
        let outside = root.url.appendingPathComponent("secret.png")
        try? Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x02]).write(to: outside)

        let markdown = """
        ![in](logo.png)

        ![out](../secret.png)

        ![remote](https://example.com/x.png)
        """
        let converted = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: documents)

        // Exactly one image was inlined: the one inside the document's folder.
        #expect(converted.html.components(separatedBy: "data:image/png;base64,").count - 1 == 1)
        #expect(!converted.html.contains("logo.png"))
        // "../secret.png" is not ours to inline, and a remote source never is;
        // both keep their own src and the CSP stops them loading.
        #expect(converted.html.contains("../secret.png"))
        #expect(converted.html.contains("https://example.com/x.png"))
    }

    @Test("An image over the 8 MB cap is left as a plain reference")
    func imageSizeCap() {
        let root = TempDirectory()
        let big = root.url.appendingPathComponent("big.png")
        try? Data(count: 8 * 1024 * 1024 + 1).write(to: big)
        let small = root.url.appendingPathComponent("small.png")
        try? Data(count: 1024).write(to: small)

        let over = MarkdownHTML.body(fromMarkdown: "![x](big.png)", baseDirectory: root.url)
        #expect(!over.html.contains("data:image/png;base64,"))
        #expect(over.html.contains("big.png"))

        let under = MarkdownHTML.body(fromMarkdown: "![x](small.png)", baseDirectory: root.url)
        #expect(under.html.contains("data:image/png;base64,"))
    }

    @Test("Images past the document's budget, notes included, keep their src")
    func imageDocumentBudget() {
        #expect(MarkdownHTML.imageBudget == 32 * 1024 * 1024)

        let root = TempDirectory()
        for name in ["a", "b", "c", "n"] {
            try? Data(count: 1024).write(to: root.url.appendingPathComponent("\(name).png"))
        }
        try? Data(count: 100).write(to: root.url.appendingPathComponent("tiny.png"))

        // 2500 bytes: a and b fit, c would take it to 3072 and does not, the
        // tiny one still fits behind it, and the note's image -- inlined after
        // the body -- finds the budget spent.
        let markdown = """
        ![a](a.png) ![b](b.png) ![c](c.png) ![tiny](tiny.png)[^1]

        [^1]: ![n](n.png)
        """
        let converted = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: root.url,
                                          imageBudget: 2500)
        #expect(converted.html.components(separatedBy: "data:image/png;base64,").count - 1 == 3)
        #expect(!converted.html.contains("\"a.png\""))
        #expect(!converted.html.contains("\"b.png\""))
        #expect(converted.html.contains("\"c.png\""))
        #expect(!converted.html.contains("\"tiny.png\""))
        #expect(converted.html.contains("\"n.png\""))

        // The same document under the real budget inlines all five.
        let roomy = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: root.url)
        #expect(roomy.html.components(separatedBy: "data:image/png;base64,").count - 1 == 5)
    }

    @Test("The portable image table recognizes only the supported extensions")
    func portableImageTypes() {
        let types = [
            "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg",
            "gif": "image/gif", "webp": "image/webp", "svg": "image/svg+xml",
            "bmp": "image/bmp", "ico": "image/x-icon", "avif": "image/avif"
        ]
        for (ext, mime) in types {
            #expect(MarkdownHTML.portableImageMIMEType(forExtension: ext) == mime)
            #expect(MarkdownHTML.portableImageMIMEType(forExtension: ext.uppercased()) == mime)
        }
        for ext in ["", "pdf", "PDF", "txt", "html", ".png", "pngx"] {
            #expect(MarkdownHTML.portableImageMIMEType(forExtension: ext) == nil)
        }
    }

    @Test("Custom CSS and style discovery use only the supplied folder")
    func styleFolders() {
        let first = TempDirectory()
        let second = TempDirectory()
        first.write(Data("body { color: red }".utf8), to: "Paper.css")
        first.write(Data(), to: "Notes.txt")
        second.write(Data("body { color: blue }".utf8), to: "Paper.css")
        let id = "custom:Paper"
        #expect(MarkdownStyle.customStyles(in: first.url).map(\.id) == [id])
        #expect(MarkdownStyle.css(forID: id, in: first.url) == "body { color: red }")
        #expect(MarkdownStyle.css(forID: id, in: second.url) == "body { color: blue }")
        #expect(MarkdownStyle.css(forID: "custom:Missing", in: first.url)
                == MarkdownHTML.builtInStyle(MarkdownStyle.defaultID))
        #expect(MarkdownStyle.css(forID: "ink", in: second.url) == MarkdownHTML.builtInStyle("ink"))
    }

    @Test("The reader inlines image and PDF figures, and nothing else")
    func imageTypes() {
        let root = TempDirectory()
        root.write(Data([0x25, 0x50, 0x44, 0x46, 0x2D]), to: "figure.pdf")
        root.write(Data("plain".utf8), to: "notes.txt")

        // A PDF figure is what a pandoc or LaTeX workflow produces, and WebKit
        // draws it in an <img>; it must keep inlining in the reader.
        let figure = MarkdownHTML.body(fromMarkdown: "![fig](figure.pdf)", baseDirectory: root.url)
        #if canImport(UniformTypeIdentifiers)
        #expect(figure.html.contains("data:application/pdf;base64,"))
        #else
        #expect(!figure.html.contains("data:"))
        #expect(figure.html.contains("figure.pdf"))
        #endif

        // A file that is not drawable is left as its reference, not embedded.
        let text = MarkdownHTML.body(fromMarkdown: "![notes](notes.txt)", baseDirectory: root.url)
        #expect(!text.html.contains("data:"))
        #expect(text.html.contains("notes.txt"))
    }

    @Test("A directory named like an image is not inlined")
    func imageMustBeRegularFile() throws {
        let root = TempDirectory()
        try FileManager.default.createDirectory(
            at: root.url.appendingPathComponent("folder.png"), withIntermediateDirectories: true)
        let html = MarkdownHTML.body(fromMarkdown: "![x](folder.png)", baseDirectory: root.url).html
        #expect(!html.contains("data:"))
        #expect(html.contains("folder.png"))
    }

    @Test("A preview's image budget is 8 MB, shared by the body and its notes")
    func previewImageBudget() {
        #expect(MarkdownHTML.previewImageBudget == 8 * 1024 * 1024)

        let root = TempDirectory()
        for name in ["a", "b", "n"] {
            root.write(Data(count: 1024), to: "\(name).png")
        }
        // 2500 bytes: both body images fit, the note's finds the budget spent
        // and, in a preview, falls back to its label.
        let markdown = """
        ![a](a.png) ![b](b.png)[^1]

        [^1]: ![n](n.png)
        """
        let small = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: root.url,
                                      imageBudget: 2500, output: .preview).html
        #expect(small.components(separatedBy: "data:image/png;base64,").count - 1 == 2)
        #expect(small.contains("[n]"))

        // Through the public entry point: two 5 MB images fit the reader's
        // 32 MB but not a preview's 8 MB, and the note pays from the same pot.
        root.write(Data(count: 5 * 1024 * 1024), to: "large.png")
        let large = """
        ![body](large.png)[^1]

        [^1]: ![note](large.png)
        """
        let reader = MarkdownHTML.body(fromMarkdown: large, baseDirectory: root.url).html
        #expect(reader.components(separatedBy: "data:image/png;base64,").count - 1 == 2)
        let preview = MarkdownHTML.body(fromMarkdown: large, baseDirectory: root.url,
                                        output: .preview).html
        #expect(preview.components(separatedBy: "data:image/png;base64,").count - 1 == 1)
        #expect(preview.contains("[note]"))
    }

    @Test("A preview sanitises first, then shows the remaining raw HTML as text")
    func previewSanitisesThenFilters() {
        let markdown = """
        # Real heading

        <script>
        window.location = "https://attacker.example/";
        </script>

        <div class="note">Kept</div>

        Inline <script>alert(1)</script>text with <b>bold</b>, <iframe src="https://x"></iframe> \
        a [quoted one](http://x.example/?q="y"&r=1) and a [forged link](glassine-outline://0).

        ```c#
        code
        ```

        Note.[^1]

        [^1]: <object data="https://x"></object> and <meta http-equiv="refresh" content="0">
        """
        let html = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: nil,
                                     output: .preview).html
        // The sanitiser removes these outright: not rendered, and not shown as
        // text either, closing tags included.
        #expect(!html.contains("script"))
        #expect(!html.contains("window.location"))
        #expect(!html.contains("iframe"))
        #expect(!html.contains("object"))
        #expect(!html.contains("refresh"))
        // What survives the sanitiser is text in a preview, except a bare
        // formatting tag.
        #expect(html.contains("&lt;div class="))
        #expect(!html.contains("<div"))
        #expect(html.contains("<b>bold</b>"))
        #expect(html.contains("alert(1)"))
        // The quote became %22 in the sanitiser and the & was escaped once by
        // the filter: no &amp;amp;, no &quot; inside the URL.
        #expect(html.contains("href=\"http://x.example/?q=%22y%22&amp;r=1\""))
        // No private outline links at all in a preview, forged or generated;
        // the heading keeps its id.
        #expect(!html.contains("glassine-outline"))
        #expect(html.contains("forged link"))
        #expect(html.contains("<h1 id=\"real-heading\">Real heading</h1>"))
        // The sanitiser's code-language rule is the one that applies.
        #expect(html.contains("class=\"language-c#\""))
        // Generated footnote HTML is added after the filter, so it is live.
        #expect(html.contains("class=\"fnref\""))
        #expect(html.contains("class=\"fnback\""))
    }

    @Test("Word count is over the plain text, not the markup")
    func wordCount() {
        let markdown = """
        # Title Here

        Some **bold** words and a [link](https://example.com/very/long/path).

        ```
        let code = 1
        ```
        """
        let converted = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: nil)
        // "Title Here" (2) + "Some bold words and a link" (6) + "let code 1" (3).
        #expect(converted.stats.words == 11)

        // A URL in a link destination is markup, not prose: it must not count.
        let bare = MarkdownHTML.body(fromMarkdown: "one two three", baseDirectory: nil)
        #expect(bare.stats.words == 3)
    }

    @Test("The page wraps the body with the CSP and both style layers")
    func pageTemplate() {
        let styling = MarkdownStyling(styleID: "manuscript",
                                      css: "/* STYLE-LAYER-MARKER */",
                                      size: 12,
                                      layout: .pages)
        let page = MarkdownHTML.page(body: "<p>Hi</p>", title: "A & B", styling: styling)
        #expect(page.contains("default-src 'none'; img-src data:; style-src 'unsafe-inline'"))
        #expect(page.contains("<title>A &amp; B</title>"))
        #expect(page.contains("/* STYLE-LAYER-MARKER */"))
        #expect(page.contains("--body-size: 12pt;"))
        #expect(page.contains("<p>Hi</p>"))
        // Paged geometry brings the keep-with-next hack; continuous does not.
        #expect(page.contains("margin-bottom: -72pt;"))
        let continuous = MarkdownHTML.page(body: "", title: "",
                                           styling: MarkdownStyling(styleID: "manuscript",
                                                                    css: "",
                                                                    size: 11,
                                                                    layout: .continuous))
        #expect(continuous.contains("body { padding: 72pt; }"))
        #expect(!continuous.contains("margin-bottom: -72pt;"))
    }

    @Test("The output variant is paginated and drops only the heading carry-over")
    func outputVariantDropsCarryOver() {
        let continuous = MarkdownStyling(styleID: "manuscript", css: "", size: 11,
                                         layout: .continuous)
        let output = continuous.paginatedWithoutCarryOver
        #expect(output.layout == .pages)
        #expect(!output.carriesHeadings)
        // The variant hook every other caller uses is untouched.
        #expect(continuous.paginated.carriesHeadings)

        let withHack = MarkdownHTML.page(body: "", title: "", styling: continuous.paginated)
        let without = MarkdownHTML.page(body: "", title: "", styling: output)
        #expect(withHack.contains("margin-bottom: -72pt;"))
        #expect(!without.contains("margin-bottom: -72pt;"))
        #expect(!without.contains("h1::after"))
        // Every other keep-together rule survives, and nothing else moves: the
        // two pages differ by exactly the carry-over block.
        #expect(without.contains("break-after: avoid;"))
        #expect(without.contains("pre, tr { break-inside: avoid; page-break-inside: avoid; }"))
        #expect(!without.contains("body { padding: 72pt; }"))
        #expect(withHack.count > without.count)
        let carryOverStart = withHack.range(of: "/* WebKit ignores break-after")!.lowerBound
        let carryOverEnd = withHack.range(of: "margin-bottom: -72pt;\n}\n")!.upperBound
        var stripped = withHack
        stripped.removeSubrange(carryOverStart..<carryOverEnd)
        #expect(stripped == without)
    }


    @Test("Raw HTML that could navigate or load is cut out; the rest passes through")
    func hostileRawHTML() {
        let markdown = """
        <meta http-equiv="refresh" content="0;url=https://attacker.example/beacon">
        <base href="https://attacker.example/">
        <link rel="prefetch" href="https://attacker.example/p">

        <div class="note">Kept</div>

        <script>
        window.location = "https://attacker.example/";
        </script>

        Inline <script>alert(1)</script>text with <b>bold</b> and <iframe src="https://x"></iframe> after.
        """
        let html = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: nil).html
        #expect(!html.contains("<meta"))
        #expect(!html.contains("<base"))
        #expect(!html.contains("<link"))
        #expect(!html.contains("<script"))
        // A block-level script goes with its contents. (Inline tags arrive as
        // separate nodes with the text between them as plain text, which is
        // exactly what it then is: text.)
        #expect(!html.contains("window.location"))
        #expect(!html.contains("<iframe"))
        #expect(!html.contains("attacker.example"))
        // Ordinary raw HTML is still what CommonMark promises.
        #expect(html.contains("<div class=\"note\">Kept</div>"))
        #expect(html.contains("<b>bold</b>"))
        #expect(html.contains("text with"))
        #expect(html.contains("after."))
    }

    @Test("Private outline links become text, and quotes in destinations cannot break the attribute")
    func linkSanitising() {
        let markdown = """
        # Real heading

        A [forged link](glassine-outline://0) and a [quoted one](http://x.example/?q="y").

        ![pic](file"name.png "say \\"hi\\"")

        ```c"x
        code
        ```
        """
        let html = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: nil).html
        // The one genuine anchor is the heading's own.
        #expect(html.components(separatedBy: "glassine-outline://").count - 1 == 1)
        #expect(html.contains("forged link"))
        #expect(!html.contains("href=\"glassine-outline://0\">forged"))
        #expect(html.contains("href=\"http://x.example/?q=%22y%22\""))
        #expect(html.contains("src=\"file%22name.png\""))
        #expect(html.contains("title=\"say &quot;hi&quot;\""))
        #expect(html.contains("class=\"language-cx\""))
    }

    /// A forbidden element start anywhere in the output, closing tags aside
    /// (an orphaned `</script>` is inert and the reader keeps it).
    private func liveForbiddenTag(in html: String) -> Bool {
        html.range(of: #"<\s*(meta|link|base|script|iframe|object|embed)\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    @Test("Inline attributes cannot write raw HTML, in the reader or in a preview",
          arguments: [MarkdownHTML.Output.pdf, .preview])
    func inlineAttributes(output: MarkdownHTML.Output) {
        // cmark parses `^[text](attributes)` with no extension, and the
        // formatter writes the attributes into a span with only `"` changed.
        let markdown = """
        ^[shown *text*](" ><meta http-equiv=refresh content=0;url=https://evil.example/><form action=https://evil.example/><input name=q></form><a href=file:///tmp/example>y</a><span x=")

        After.
        """
        let html = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: nil, output: output).html
        for tag in ["<meta", "<form", "<input", "<span", "<a "] {
            #expect(!html.contains(tag), "\(tag) in \(html)")
        }
        #expect(!html.contains("evil.example"))
        #expect(!html.contains("file:"))
        // The bracketed text is kept, formatting and all.
        #expect(html.contains("<p>shown <em>text</em></p>"))
        #expect(html.contains("<p>After.</p>"))
    }

    @Test("Inline attributes are refused wherever they nest",
          arguments: [MarkdownHTML.Output.pdf, .preview])
    func nestedInlineAttributes(output: MarkdownHTML.Output) {
        // The visitors for links and images are the rewriters' own, and a
        // heading's HTML is generated apart from the formatter: each is a
        // place a child could slip past the default visit.
        let payload = #"^[x](" ><meta http-equiv=refresh content=0;url=https://evil.example/><form action=https://evil.example/>)"#
        let contexts = [
            "![\(payload)](picture.png)",
            "[\(payload)](https://example.com/)",
            "# Heading \(payload)",
            "| a |\n|---|\n| \(payload) |",
            "> *\(payload)*",
            "- **\(payload)**",
            "Text[^1]\n\n[^1]: \(payload)",
        ]
        for markdown in contexts {
            let html = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: nil, output: output).html
            for tag in ["<meta", "<form", "data-attributes"] {
                #expect(!html.contains(tag), "\(tag) from \(markdown): \(html)")
            }
        }
    }

    private func nodeTypes(_ markup: Markup) -> [String] {
        [String(describing: type(of: markup))] + markup.children.flatMap { nodeTypes($0) }
    }

    @Test("Node types the sanitiser does not know keep their text and lose their markup",
          arguments: [MarkdownHTML.Output.pdf, .preview])
    func unknownNodesFailClosed(output: MarkdownHTML.Output) throws {
        // One of each node the pipeline's own parse does not produce today,
        // each carrying a payload the formatter would write unescaped, or a
        // name or argument it would at least not escape.
        let payload = #"" ><b id="leak">"#
        let document = Document(
            Paragraph(InlineAttributes(attributes: payload, Emphasis(Text("attributed")))),
            Paragraph(Text("A "), SymbolLink(destination: #"<b id="leak">"#), Text(" symbol.")),
            BlockDirective(name: "Directive", argumentText: payload,
                           children: Paragraph(Text("Directive body."))),
            DoxygenParameter(name: payload, children: Paragraph(Text("Parameter."))),
            DoxygenReturns(children: Paragraph(Text("Returns."))),
            DoxygenNote(children: Paragraph(Text("Note."))),
            DoxygenAbstract(children: Paragraph(Text("Abstract."))),
            DoxygenDiscussion(children: Paragraph(Text("Discussion."))),
            CustomBlock([Paragraph(Text("Custom block "), CustomInline("custom inline"))])
        )
        let unknown = ["InlineAttributes", "SymbolLink", "BlockDirective", "DoxygenParameter",
                       "DoxygenReturns", "DoxygenNote", "DoxygenAbstract", "DoxygenDiscussion",
                       "CustomBlock", "CustomInline"]
        // Not vacuous: every one of them is in the tree going in.
        #expect(Set(unknown).isSubset(of: Set(nodeTypes(document))))

        let clean = MarkdownHTML.sanitised(document, output: output)
        let remaining = Set(nodeTypes(clean))
        for type in unknown { #expect(!remaining.contains(type), "\(type) survived") }

        let html = HTMLFormatter.format(clean)
        #expect(!html.contains("<b"), "\(html)")
        #expect(!html.contains("<span"))
        #expect(!html.contains("data-attributes"))
        for text in ["<em>attributed</em>", "Directive body.", "Parameter.", "Returns.", "Note.",
                     "Abstract.", "Discussion.", "Custom block ", "custom inline"] {
            #expect(html.contains(text), "\(text) missing from \(html)")
        }
        // A leaf that had text to show shows it as text.
        #expect(html.contains("&lt;b id="))
    }

    @Test("The same node types are neutralised when real parsing produces them")
    func unknownNodesFromParsing() throws {
        let markdown = """
        A ``<b id="leak">`` symbol link.

        @Directive(argument: "<b>") {
          Directive body.
        }
        """
        let document = Document(parsing: markdown,
                                options: [.parseBlockDirectives, .parseSymbolLinks])
        let before = Set(nodeTypes(document))
        #expect(before.contains("SymbolLink") && before.contains("BlockDirective"))
        let html = HTMLFormatter.format(MarkdownHTML.sanitised(document, output: .pdf))
        #expect(!html.contains("<b"), "\(html)")
        #expect(html.contains("Directive body."))
    }

    @Test("The page's CSP also forbids a base URL and form submission")
    func cspBackstop() {
        let page = MarkdownHTML.page(body: "", title: "",
                                     styling: MarkdownStyling(styleID: "manuscript", css: "",
                                                              size: 12, layout: .pages))
        #expect(page.contains("content=\"default-src 'none'; img-src data:; "
                              + "style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'\""))
    }

    @Test("A forbidden tag rebuilt by removing another, or left without its >, does not survive",
          arguments: [
            "<div>\n<me<link>ta http-equiv=\"refresh\" content=\"0;url=https://evil.example/\">\n</div>",
            "<div>\n<scr<base>ipt src=\"https://evil.example/x.js\"></script>\n</div>",
            "<div>\n<me<link><link>ta http-equiv=\"refresh\" content=\"0\">\n</div>",
            "<base href=\"https://evil.example/\"\n\nA [relative](#frag) link.",
            "<link rel=\"preconnect\" href=\"https://evil.example/\"\n\nA [relative](#frag) link.",
            "<div>\n<meta http-equiv=\"refresh\" content=\"0;url=https://evil.example/\"\n\nA [relative](#frag) link.",
            "<div>\n<META\thttp-equiv=refresh content=\"0;url=https://evil.example/\"\n\nA [relative](#frag) link.",
            "<div>\n<x title=\"<script>\">kept?</x>\n</div>"
          ])
    func reassembledAndUnterminatedTags(markdown: String) {
        let html = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: nil).html
        #expect(!liveForbiddenTag(in: html), "\(html)")
        // What follows an unterminated tag's node is untouched.
        if markdown.contains("[relative]") {
            #expect(html.contains("<p>A <a href=\"#frag\">relative</a> link.</p>"))
        }
    }

    @Test("Tag scanning keeps ordinary raw HTML exactly as written")
    func tagScannerPassesOrdinaryHTML() {
        let markdown = """
        <div class="note" title="a > b">Kept <metadata>x</metadata> <links/> a < b</div>

        Inline <b>bold</b>, <basefont>, <meta-data> and a closing </script> tag.
        """
        let html = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: nil).html
        #expect(html.contains(#"<div class="note" title="a > b">Kept <metadata>x</metadata> <links/> a < b</div>"#))
        #expect(html.contains("<b>bold</b>"))
        #expect(html.contains("<basefont>"))
        #expect(html.contains("</script>"))
        // `\b` as before: a hyphen ends the name, so this one goes.
        #expect(!html.contains("<meta-data>"))
    }

    #if !os(iOS)
    @Test("Unterminated and repeated tags are sanitised within a bounded subprocess")
    func tagScanningScales() async {
        await #expect(processExitsWith: .success) {
            // The regex this replaced backtracked from every `<` to the end of
            // the node: 96 KB of `<meta ` took about 14 s per pass. Kill only
            // the child if that behaviour returns.
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { exit(124) }
            for (unit, count) in [("<meta ", 16_000), ("<meta ", 100_000), ("<x <meta ", 100_000),
                                  ("<scr<base>ipt ", 100_000), ("<script>", 100_000), ("<x ", 100_000)] {
                // No `>` after the run: one at the end would let the first
                // tag match all of it at once.
                let markdown = "<div>\n" + String(repeating: unit, count: count)
                let html = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: nil).html
                guard html.range(of: #"<\s*(meta|link|base|script|iframe|object|embed)\b"#,
                                 options: [.regularExpression, .caseInsensitive]) == nil else { exit(1) }
            }
        }
    }
    #endif

    @Test("Raw HTML cannot forge a private outline link")
    func rawOutlineLinks() {
        let markdown = """
        # Real heading

        One <a href="glassine-outline://0">plain</a>, <A HREF='GLASSINE-OUTLINE://0'>upper</A>, \
        <a href="glassine&#45;outline://0">numeric</a>, <a href="&#x67;lassine-outline:0">hex</a>, \
        <a href="glassine-out&#108ine://0">unterminated</a>, \
        <a href="glassine-outline&colon;//0">named</a>, <a href="glassine-out&Tab;line://0">tab</a> \
        and <a href="https://example.com/">ordinary</a>.

        <div><a href=" glassine-outline://0">block</a></div>
        """
        let html = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: nil).html
        // The heading's own anchor is the only one.
        #expect(html.lowercased().components(separatedBy: "glassine-outline").count - 1 == 1, "\(html)")
        for encoded in ["&#45;outline", "&#x67;lassine", "&#108ine", "outline&colon;", "&Tab;line"] {
            #expect(!html.contains(encoded))
        }
        // The link text stays, as it does for a Markdown link to the scheme.
        for text in ["plain", "upper", "numeric", "hex", "unterminated", "named", "tab", "block"] {
            #expect(html.contains(text))
        }
        #expect(html.contains("<a href=\"https://example.com/\">ordinary</a>"))
    }

    @Test("A symlink pointing outside the document's folder is not inlined")
    func imageSymlinkEscape() throws {
        let root = TempDirectory()
        let documents = root.url.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let secret = root.url.appendingPathComponent("secret.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x03]).write(to: secret)
        let legit = documents.appendingPathComponent("logo.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x04]).write(to: legit)
        // A file link out of the folder, and a directory link out of it.
        try FileManager.default.createSymbolicLink(at: documents.appendingPathComponent("link.png"),
                                                   withDestinationURL: secret)
        try FileManager.default.createSymbolicLink(at: documents.appendingPathComponent("up"),
                                                   withDestinationURL: root.url)

        let markdown = """
        ![a](link.png)

        ![b](up/secret.png)

        ![c](logo.png)
        """
        let html = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: documents).html
        #expect(html.components(separatedBy: "data:image/png;base64,").count - 1 == 1)
        #expect(html.contains("link.png"))
        #expect(html.contains("up/secret.png"))
        #expect(!html.contains("logo.png"))
    }

    @Test("Windows line endings do not break front matter or footnotes")
    func carriageReturns() {
        let markdown = "---\r\ntitle: Memo\r\n---\r\n# Heading\r\n\r\nSee note.[^a]\r\n\r\n"
            + "[^a]: The note.\r\n\r\nA body paragraph after the note.\r\n\r\n"
            + "```\r\ncode\r\n```\r\n\r\n[^b]: Unused.\r\n"
        let html = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: nil).html
        #expect(!html.contains("title: Memo"))
        #expect(html.contains("The note."))
        // The paragraph after the definition is body text, ahead of the notes.
        let paragraph = html.range(of: "A body paragraph after the note.")
        let section = html.range(of: "<section class=\"footnotes\">")
        #expect(paragraph != nil && section != nil)
        if let paragraph, let section { #expect(paragraph.lowerBound < section.lowerBound) }
        #expect(!html.contains("Unused."))
    }
    @Test("Every built-in style id resolves, and an unknown one falls back")
    func builtInStyles() {
        for style in MarkdownStyle.builtIns {
            #expect(!MarkdownHTML.builtInStyle(style.id).isEmpty)
        }
        #expect(MarkdownHTML.builtInStyle("nonsense")
                == MarkdownHTML.builtInStyle(MarkdownStyle.defaultID))
    }
}

/// Markdown footnotes -- the Pandoc/GitHub/Obsidian extension cmark-gfm has and
/// swift-markdown never turns on, so `MarkdownFootnotes` implements it: the
/// definitions come out of the text before the parse, the references are
/// rewritten in the tree, and the notes are appended as a section.
@Suite("Markdown footnotes")
struct MarkdownFootnoteTests {

    private func convert(_ markdown: String) -> (html: String,
                                                 headings: [MarkdownHeading],
                                                 stats: MarkdownStats) {
        MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: nil)
    }

    @Test("A reference and its definition become a marker and a note")
    func basic() {
        let html = convert("""
        The report said so.[^gao]

        [^gao]: GAO Report 24-1.
        """).html

        #expect(html.contains(
            "<sup class=\"fnref\" id=\"fnref-gao\"><a href=\"#fn-gao\">1</a></sup>"))
        #expect(html.contains("<section class=\"footnotes\">"))
        #expect(html.contains("<li id=\"fn-gao\">"))
        #expect(html.contains("GAO Report 24-1."))
        #expect(html.contains("<a class=\"fnback\" href=\"#fnref-gao\">\u{21A9}</a></p>"))
        // The definition line itself is gone from the prose.
        #expect(!html.contains("[^gao]:"))
        #expect(!html.contains("[^gao]"))
    }

    @Test("Two references to one label share a number and never share an id")
    func repeatedReference() {
        let html = convert("""
        First.[^a] Second.[^a]

        [^a]: Once.
        """).html

        #expect(html.components(separatedBy: "href=\"#fn-a\">1</a>").count - 1 == 2)
        #expect(html.contains("id=\"fnref-a\""))
        #expect(html.contains("id=\"fnref-a-2\""))
        // One note, listed once.
        #expect(html.components(separatedBy: "<li id=\"fn-a\">").count - 1 == 1)
    }

    @Test("A repeated reference cannot take another footnote's back-link target")
    func reviewFootnoteCollision() throws {
        let html = convert("""
        First.[^a] Again.[^a] Other.[^a-2]

        [^a]: First note.
        [^a-2]: Other note.
        """).html
        let targets = html.components(separatedBy: "class=\"fnback\" href=\"#").dropFirst()
            .map { String($0.prefix { $0 != "\"" }) }
        try #require(targets.count == 2)
        #expect(Set(targets).count == 2)
        for target in targets {
            #expect(html.components(separatedBy: "id=\"\(target)\"").count - 1 == 1)
        }
    }

    @Test("Heading ids skip rendered footnotes, their markers and their repeat targets")
    func headingAndFootnoteIDs() {
        let converted = convert("""
        # FN A
        # FNREF A
        # FNREF A 2
        # FN Unused

        First.[^a] Again.[^a]

        [^a]: First note.
        [^unused]: Another note.
        """)
        #expect(converted.headings.map(\.slug) == ["fn-a-1", "fnref-a-1", "fnref-a-2-1", "fn-unused"])
    }

    @Test("Numbering follows first reference, not the order of the definitions")
    func numberingByReference() {
        let html = convert("""
        Beta first.[^beta] Then alpha.[^alpha]

        [^alpha]: The alpha note.
        [^beta]: The beta note.
        """).html

        #expect(html.contains("<a href=\"#fn-beta\">1</a>"))
        #expect(html.contains("<a href=\"#fn-alpha\">2</a>"))
        // And the list is in number order.
        let beta = html.range(of: "<li id=\"fn-beta\">")
        let alpha = html.range(of: "<li id=\"fn-alpha\">")
        #expect(beta != nil && alpha != nil)
        if let beta, let alpha { #expect(beta.lowerBound < alpha.lowerBound) }
    }

    @Test("A definition runs on through lazy and indented continuation lines")
    func continuations() {
        let converted = convert("""
        Text.[^long]

        [^long]: The first line
        lazily continued on the next.

            And a second paragraph, indented.

        A plain paragraph that is not part of the note.
        """)

        #expect(converted.html.contains("lazily continued on the next."))
        #expect(converted.html.contains("<p>And a second paragraph, indented."))
        // Two paragraphs inside the one note; the back-link is in the last.
        #expect(converted.html.contains(
            "indented.<a class=\"fnback\" href=\"#fnref-long\">\u{21A9}</a></p>"))
        // The unindented paragraph after the blank line ended the note and is
        // still body text, ahead of the notes section.
        let paragraph = converted.html.range(of: "A plain paragraph that is not part of the note.")
        let section = converted.html.range(of: "<section class=\"footnotes\">")
        #expect(paragraph != nil && section != nil)
        if let paragraph, let section { #expect(paragraph.lowerBound < section.lowerBound) }
    }

    @Test("Code spans and fenced blocks are left exactly as written")
    func code() {
        let html = convert("""
        Real one.[^x] Literal `[^x]` in code.

        ```
        [^x]: not a definition
        [^x] not a reference
        ```

        [^x]: The note.
        """).html

        // Exactly one marker, and the code kept its brackets.
        #expect(html.components(separatedBy: "class=\"fnref\"").count - 1 == 1)
        #expect(html.contains("<code>[^x]</code>"))
        #expect(html.contains("[^x]: not a definition"))
        #expect(html.contains("[^x] not a reference"))
        // The definition inside the fence was not lifted out: the note is the
        // real one below it.
        #expect(html.contains("The note."))
    }

    @Test("A backtick line with a backtick after its opening run is not a fence")
    func backtickInfoString() {
        // CommonMark: a backtick fence's info string cannot contain a
        // backtick, so this line is a paragraph with a code span in it.
        let html = convert("```inline``` text\n\nSee the note.[^1]\n\n[^1]: The note.\n").html
        #expect(html.contains("<p><code>inline</code> text</p>"))
        #expect(html.contains("class=\"fnref\""))
        #expect(html.contains("The note."))
        #expect(!html.contains("[^1]"))

        // A tilde fence may carry one, and still hides a definition-shaped line.
        let tilde = convert("~~~ a`b\n[^1]: not a definition\n~~~\n\nText.[^1]\n\n[^1]: Real.\n").html
        #expect(tilde.contains("[^1]: not a definition"))
        #expect(tilde.contains("Real."))
        #expect(tilde.components(separatedBy: "class=\"fnref\"").count - 1 == 1)
    }

    @Test("A label cannot contain an opening bracket, at either end")
    func bracketInLabel() {
        // As in GFM, where a footnote label follows the link label rules.
        let html = convert("Text.[^a[b]\n\n[^a[b]: Not a note.\n").html
        #expect(!html.contains("class=\"fnref\""))
        #expect(html.contains("[^a[b]: Not a note."))
        // A reference straight after a stray `[^` is still found.
        let after = convert("Odd [^[^n] here.\n\n[^n]: The note.\n").html
        #expect(after.contains("Odd [^<sup class=\"fnref\""))
    }

    @Test("An escaped reference still becomes a marker")
    func escapedReference() {
        // Left alone: cmark merges adjacent text nodes when it finishes, so
        // the tree no longer shows that the `[` was escaped. This records the
        // behaviour, and fails once something fixes it.
        withKnownIssue("cmark removes the backslash before the Referencer sees the text") {
            let html = convert("Literal \\[^1] here.\n\n[^1]: The note.\n").html
            #expect(!html.contains("class=\"fnref\""))
        }
    }

    #if !os(iOS)
    @Test("An unclosed run of reference openers is scanned within a bounded subprocess")
    func referenceScanScales() async {
        await #expect(processExitsWith: .success) {
            // Each `[^` used to scan to the next `]` or space, which here is
            // the end of the run. Kill only the child if that returns.
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { exit(124) }
            let run = String(repeating: "[^a", count: 100_000)
            var referencer = MarkdownFootnotes.Referencer(slugs: ["a": "a"])
            let document = Document(Paragraph(Text(run + "[^a] end")))
            guard let rewritten = referencer.visit(document),
                  referencer.order == ["a"],
                  HTMLFormatter.format(rewritten).hasSuffix("<a href=\"#fn-a\">1</a></sup> end</p>\n")
            else { exit(1) }
        }
    }
    #endif

    @Test("A heading immediately after a definition stays in the body and outline",
          arguments: [false, true])
    func headingAfterDefinition(referenced: Bool) throws {
        let converted = convert("Intro.\(referenced ? "[^n]" : "")\n\n[^n]: A note.\n# Actual section\nThis belongs in the document body.")
        #expect(converted.headings.map(\.title) == ["Actual section"])
        let heading = try #require(converted.html.range(of: "<h1 id=\"actual-section\">"))
        let paragraph = try #require(converted.html.range(of: "<p>This belongs in the document body.</p>"))
        #expect(heading.lowerBound < paragraph.lowerBound)
        if referenced {
            let notes = try #require(converted.html.range(of: "<section class=\"footnotes\">"))
            #expect(paragraph.upperBound < notes.lowerBound)
        } else {
            #expect(!converted.html.contains("A note."))
        }
    }

    @Test("Paragraph-interrupting blocks end a footnote's lazy continuation", arguments: [
        "# Heading", "   ### Heading", "```swift\nlet value = 1\n```",
        "~~~\ncode\n~~~", "> Quotation", "- Item", "+ Item", "* Item",
        "1. Item", "1) Item", "---", "* * *", "___",
        "<div>Block</div>", "<!-- comment -->", "<?instruction?>", "<![CDATA[data]]>"
    ])
    func interruptingBlocks(block: String) {
        let notes = MarkdownFootnotes.extract(from: "[^n]: A note.\n\(block)")
        #expect(notes.bodies["n"] == "A note.")
        #expect(notes.text.contains(block))
        let actual = convert("[^n]: A note.\n\(block)")
        #expect(actual.html == convert(block).html)
    }

    @Test("Block-like text that cannot interrupt a paragraph stays in the note", arguments: [
        "ordinary continuation", "#not-a-heading", "####### Too many hashes",
        "2. Not a starting list", "-", "*", "<span>inline</span>", "===",
        "```invalid`info"
    ])
    func noninterruptingContinuation(line: String) {
        let notes = MarkdownFootnotes.extract(from: "[^n]: A note.\n\(line)")
        #expect(notes.bodies["n"] == "A note.\n\(line)")
        #expect(notes.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @Test("Explicitly indented note blocks stay in the note", arguments: ["    ", "\t"])
    func indentedBlocks(indent: String) {
        let block = ["# Note heading", "", "- Note item", "", "```", "note code", "```"]
        let source = block.map { $0.isEmpty ? "" : indent + $0 }.joined(separator: "\n")
        let converted = convert("Text.[^n]\n\n[^n]: A note.\n\(source)\n\nBody after the note.")
        #expect(converted.headings.isEmpty)
        let note = converted.html.components(separatedBy: "<section class=\"footnotes\">").last ?? ""
        #expect(note.contains("<h1>Note heading</h1>"))
        #expect(note.contains("<li><p>Note item</p>"))
        #expect(note.contains("<pre><code>note code\n</code></pre>"))
        #expect(!note.contains("Body after the note."))
    }

    @Test("A reference with no definition stays literal text")
    func undefined() {
        let html = convert("Nothing defines this.[^ghost]\n").html
        #expect(html.contains("[^ghost]"))
        #expect(!html.contains("class=\"fnref\""))
        #expect(!html.contains("<section class=\"footnotes\">"))
    }

    @Test("A definition that is only a URL is a note, not a link reference")
    func singleTokenDefinition() {
        // cmark reads `[^1]: https://example.com` as a *link reference
        // definition* and would turn `[^1]` into a link to it; the text pass
        // has to take the line out before the parser ever sees it.
        let html = convert("""
        See the site.[^1]

        [^1]: https://example.com
        """).html

        #expect(html.contains("<a href=\"#fn-1\">1</a>"))
        #expect(!html.contains("<a href=\"https://example.com\">[^1]</a>"))
        #expect(html.contains("<li id=\"fn-1\">"))
        #expect(html.contains("https://example.com"))
    }

    @Test("A note's own Markdown is rendered")
    func noteMarkdown() {
        let html = convert("""
        Cited.[^n]

        [^n]: See *Sorrells*, [287 U.S. 435](https://example.com/sorrells), and `code`.
        """).html

        #expect(html.contains("<em>Sorrells</em>"))
        #expect(html.contains("<a href=\"https://example.com/sorrells\">287 U.S. 435</a>"))
        #expect(html.contains("<code>code</code>"))
    }

    @Test("A document with no footnotes gets no notes section")
    func none() {
        let html = convert("# Title\n\nJust prose, with a [link](https://example.com).\n").html
        #expect(!html.contains("footnotes"))
        #expect(!html.contains("fnref"))
    }

    @Test("An unreferenced definition is dropped")
    func unreferenced() {
        let html = convert("""
        Body text.

        [^unused]: Nobody points at this.
        """).html

        #expect(!html.contains("<section class=\"footnotes\">"))
        #expect(!html.contains("Nobody points at this."))
        #expect(!html.contains("[^unused]"))
    }

    @Test("The word count includes the notes and not the markers")
    func words() {
        // "Body text here" (3) + the note's "One two three four" (4).
        let converted = convert("""
        Body text here.[^w]

        [^w]: One two three four.
        """)
        #expect(converted.stats.words == 7)
    }

    @Test("Front matter is still stripped when the document has footnotes")
    func withFrontMatter() {
        let converted = convert("""
        ---
        title: Memo
        ---
        # Heading

        Text.[^f]

        [^f]: A note.
        """)
        #expect(!converted.html.contains("title: Memo"))
        #expect(converted.headings.map(\.title) == ["Heading"])
        #expect(converted.html.contains("<li id=\"fn-f\">"))
    }

    @Test("A footnote in a heading stays out of the outline label")
    func inHeading() {
        let converted = convert("""
        ## A Heading[^h]

        [^h]: The note.
        """)
        #expect(converted.headings.map(\.title) == ["A Heading"])
        #expect(converted.html.contains("class=\"fnref\""))
    }

    @Test("A label with awkward characters still makes one usable id")
    func slugging() {
        let html = convert("""
        Text.[^a b?]

        [^a b?]: Not a footnote -- the label has a space.
        """).html
        // A label may not contain whitespace, so this is literal text.
        #expect(!html.contains("class=\"fnref\""))

        let punctuated = convert("""
        Text.[^note.1]

        [^note.1]: Punctuated label.
        """).html
        #expect(punctuated.contains("id=\"fn-note-1\""))
        #expect(punctuated.contains("href=\"#fn-note-1\""))
    }

    @Test("A note that ends in a code block gets its back-link appended, not spliced earlier")
    func backLinkAfterCodeBlock() {
        let html = convert("""
        Text.[^code]

        [^code]: A paragraph first.

            ```
            then code
            ```
        """).html
        #expect(html.contains("<p>A paragraph first.</p>"))
        let arrow = html.range(of: "<a class=\"fnback\" href=\"#fnref-code\">")
        let code = html.range(of: "then code")
        #expect(arrow != nil && code != nil)
        if let arrow, let code { #expect(code.lowerBound < arrow.lowerBound) }
    }

    @Test("Slugs that collide with a later label still come out unique")
    func slugCollisions() {
        let html = convert("""
        One.[^a-b-3] Two.[^a.b] Three.[^a-b]

        [^a-b-3]: First.
        [^a.b]: Second.
        [^a-b]: Third.
        """).html
        let ids = html.components(separatedBy: "<li id=\"fn-").dropFirst()
            .compactMap { $0.split(separator: "\"").first.map(String.init) }
        #expect(ids.count == 3)
        #expect(Set(ids).count == 3)
    }
}

/// Same-document heading links. Every heading carries a GitHub-style `id`, and
/// WebKit's print path turns a `#slug` link into a real internal `GoTo`
/// destination, so a hand-written table of contents is live in the rendered
/// PDF without any rewriting of the links themselves.
@Suite("Markdown heading anchors")
struct MarkdownHeadingAnchorTests {

    #if !os(iOS)
    @Test("Mac outline markers are siblings of the heading's links", arguments: [
        ("[Fully linked](https://example.com)", "<a href=\"https://example.com\">Fully linked</a>"),
        ("[Leading](https://example.com) link", "<a href=\"https://example.com\">Leading</a> link"),
        ("Middle [link](https://example.com) here", "Middle <a href=\"https://example.com\">link</a> here")
    ])
    func linkedHeadingMarkers(markdown: String, inner: String) throws {
        let converted = MarkdownHTML.body(fromMarkdown: "## " + markdown, baseDirectory: nil)
        let marker = try #require(converted.html.range(of: "glassine-outline://0"))
        let markerEnd = try #require(converted.html.range(of: "</a>", range: marker.upperBound..<converted.html.endIndex))
        #expect(converted.html[marker.upperBound..<markerEnd.lowerBound].contains(
            "aria-hidden=\"true\" style=\"position: absolute; width: 1pt; height: 1em;\">&#160;"))
        #expect(converted.html[markerEnd.upperBound...].hasPrefix(inner + "</h2>"))
        #expect(converted.headings.count == 1)
        let preview = MarkdownHTML.body(fromMarkdown: "## " + markdown, baseDirectory: nil, output: .preview)
        #expect(preview.html == "<h2 id=\"\(converted.headings[0].slug)\">\(inner)</h2>\n")
    }
    #endif

    private func html(_ markdown: String) -> String {
        MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: nil).html
    }

    @Test("Slugs lower-case, drop punctuation, and turn spaces into hyphens")
    func slugShape() {
        let output = html("""
        # The Court's *Ruling*: Sorrells v. United States (1932)

        ## Snake_case and hyphen-ated words

        ### 42
        """)
        #expect(output.contains("<h1 id=\"the-courts-ruling-sorrells-v-united-states-1932\">"))
        #expect(output.contains("<h2 id=\"snake_case-and-hyphen-ated-words\">"))
        #expect(output.contains("<h3 id=\"42\">"))
    }

    @Test("Letters outside ASCII survive; a heading with no letters still gets an id")
    func slugUnicode() {
        let output = html("# Über Größe\n\n## ¡¿?!\n")
        #expect(output.contains("<h1 id=\"über-größe\">"))
        #expect(output.contains("<h2 id=\"section\">"))
    }

    @Test("Repeated titles are numbered the way GitHub numbers them")
    func slugRepeats() {
        let output = html("# Notes\n\n# Notes\n\n# Notes\n")
        #expect(output.contains("id=\"notes\">"))
        #expect(output.contains("id=\"notes-1\">"))
        #expect(output.contains("id=\"notes-2\">"))
    }

    @Test("A link to a heading matches that heading's id; a link to nothing is left alone")
    func links() {
        let output = html("""
        [Go](#background) and [nowhere](#no-such-thing) and
        [out](https://example.com/#background).

        ## Background
        """)
        #expect(output.contains("<a href=\"#background\">Go</a>"))
        #expect(output.contains("<h2 id=\"background\">"))
        // The dead fragment and the external URL are emitted exactly as written.
        #expect(output.contains("<a href=\"#no-such-thing\">nowhere</a>"))
        #expect(output.contains("<a href=\"https://example.com/#background\">out</a>"))
    }

    @Test("A footnote reference in a heading leaves the id and the outline label clean")
    func headingWithFootnote() {
        let converted = MarkdownHTML.body(fromMarkdown: """
        ## The Rule[^r]

        [^r]: The note.
        """, baseDirectory: nil)
        #expect(converted.html.contains("<h2 id=\"the-rule\">"))
        #expect(converted.headings.map(\.title) == ["The Rule"])
    }

    @Test("Heading ids stay unique when a numbered title collides with a repeat's suffix")
    func slugsAreUnique() {
        // "Notes 1" slugs to notes-1, which the second "Notes" already holds.
        let after = MarkdownHTML.body(fromMarkdown: "# Notes\n\n# Notes\n\n# Notes 1\n\n# Notes\n",
                                      baseDirectory: nil)
        #expect(after.headings.map(\.slug) == ["notes", "notes-1", "notes-1-1", "notes-2"])
        // The other order: the numbered title comes first and the repeat steps past it.
        let before = MarkdownHTML.body(fromMarkdown: "# Notes 1\n\n# Notes\n\n# Notes\n\n# Notes\n",
                                       baseDirectory: nil)
        #expect(before.headings.map(\.slug) == ["notes-1", "notes", "notes-2", "notes-3"])
        for converted in [after, before] {
            for slug in converted.headings.map(\.slug) {
                #expect(converted.html.components(separatedBy: " id=\"\(slug)\"").count == 2)
            }
        }
    }

    @Test("Each heading's slug is exactly the id written for it, in both outputs")
    func slugField() {
        let markdown = "# Notes\n\n## Notes\n\n### ¡¿?!\n\n## Über *Größe*[^n]\n\n[^n]: Note.\n"
        for output in [MarkdownHTML.Output.pdf, .preview] {
            let converted = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: nil,
                                              output: output)
            #expect(converted.headings.map(\.slug) == ["notes", "notes-1", "section", "über-größe"])
            let ids = converted.html.components(separatedBy: " id=\"").dropFirst()
                .compactMap { $0.split(separator: "\"").first.map(String.init) }
                .filter { !$0.hasPrefix("fn") }
            #expect(ids == converted.headings.map(\.slug))
        }
    }

    @Test("The outline anchor is still inside the heading, after the id")
    func anchorSurvives() {
        let output = html("# One\n\n## Two\n")
        #if !os(iOS)
        #expect(output.contains("<h1 id=\"one\"><a class=\"fh\" href=\"glassine-outline://0\" "))
        #expect(output.contains("&#160;</a>One</h1>"))
        #expect(output.contains("<h2 id=\"two\"><a class=\"fh\" href=\"glassine-outline://1\" "))
        #expect(output.contains("&#160;</a>Two</h2>"))
        #else
        #expect(output.contains("<h1 id=\"one\"><a class=\"fh\" href=\"glassine-outline://0\">One</a></h1>"))
        #expect(output.contains("<h2 id=\"two\"><a class=\"fh\" href=\"glassine-outline://1\">Two</a></h2>"))
        #endif
    }
}
