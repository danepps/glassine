import Foundation
import Markdown
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// How rendered Markdown is laid out: real Letter pages, or one tall page the
/// reader scrolls through without a break.
public enum MarkdownLayout: Int, Sendable {
    case pages = 0, continuous = 1

    public var title: String {
        switch self {
        case .pages: return "Pages"
        case .continuous: return "Continuous"
        }
    }
}

/// A stylesheet for rendered Markdown: one of the built-ins, whose CSS lives in
/// `MarkdownHTML`, or a `.css` file the reader dropped into the styles folder.
public struct MarkdownStyle: Equatable, Sendable {
    public var id: String
    public var title: String
    /// nil for a built-in.
    public var url: URL?

    public init(id: String, title: String, url: URL? = nil) {
        self.id = id
        self.title = title
        self.url = url
    }

    public static let defaultID = "manuscript"
    public static let customPrefix = "custom:"

    public static let builtIns: [MarkdownStyle] = [
        MarkdownStyle(id: "manuscript", title: "Manuscript"),
        MarkdownStyle(id: "modern", title: "Modern"),
        MarkdownStyle(id: "github", title: "GitHub"),
        MarkdownStyle(id: "antique", title: "Antique"),
        MarkdownStyle(id: "ink", title: "Ink"),
        MarkdownStyle(id: "academic", title: "Academic")
    ]

    /// The `.css` files in the supplied folder, in name order. Read every time the Style
    /// menu opens, so a newly dropped file needs no relaunch.
    package static func customStyles(in folder: URL) -> [MarkdownStyle] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "css" }
            .map { url in
                let name = url.deletingPathExtension().lastPathComponent
                return MarkdownStyle(id: customPrefix + name, title: name, url: url)
            }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// The style layer for an id: a built-in's CSS, or a custom file read from
    /// disk. A custom style whose file has gone away falls back to the default.
    package static func css(forID id: String, in folder: URL) -> String {
        guard id.hasPrefix(customPrefix) else { return MarkdownHTML.builtInStyle(id) }
        let name = String(id.dropFirst(customPrefix.count))
        let url = folder.appendingPathComponent(name).appendingPathExtension("css")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return MarkdownHTML.builtInStyle(defaultID)
        }
        return text
    }
}

/// Everything the stylesheet depends on, carried as a value so the HTML
/// can be built off the main thread.
public struct MarkdownStyling: Equatable, Sendable {
    public var styleID: String
    /// The style layer: the CSS that sets the base layer's variables.
    public var css: String
    public var size: Int
    public var layout: MarkdownLayout
    /// Whether paged geometry includes the keep-with-next hack that carries a
    /// heading stranded at the foot of a page over to the next one. True
    /// everywhere except the iOS output path; see `paginatedWithoutCarryOver`.
    public var carriesHeadings = true

    public init(styleID: String, css: String, size: Int, layout: MarkdownLayout) {
        self.styleID = styleID
        self.css = css
        self.size = size
        self.layout = layout
    }

    /// The same styling, paginated: an export is a document to file or print,
    /// never one 40-inch page.
    public var paginated: MarkdownStyling {
        var copy = self
        copy.layout = .pages
        return copy
    }

    /// Paginated, without the heading carry-over: what iOS exports and prints.
    ///
    /// iOS typesets pages through `UIPrintPageRenderer`, which leaves a clipped
    /// copy of every carried-over heading below the printable band of the page
    /// it left. The reader filters those out of its own find results, but a
    /// file that leaves the app takes them along, and Preview, Acrobat or a
    /// recipient's search then finds each such heading twice. Without the hack
    /// a heading can occasionally be orphaned at the foot of a page -- a
    /// visible flaw, but an honest one, where duplicated invisible text is a
    /// confusing one. The on-screen reader keeps the hack, and so does the
    /// Mac, whose `WKPrintingView` leaves no ghosts.
    public var paginatedWithoutCarryOver: MarkdownStyling {
        var copy = paginated
        copy.carriesHeadings = false
        return copy
    }
}

/// Word count for a Markdown document.
public struct MarkdownStats: Equatable, Sendable {
    public var words: Int

    public init(words: Int) { self.words = words }
}

/// One heading of a Markdown document, in document order. `index` is what the
/// `glassine-outline://` anchor in the HTML carries, so a link annotation in the
/// rendered PDF names exactly one heading. `slug` is the `id` the heading was
/// given in the HTML, exactly as written there (never empty for a heading the
/// renderer produced; empty for one built by hand without it).
public struct MarkdownHeading: Sendable {
    public var level: Int
    public var title: String
    public var index: Int
    public var slug: String

    public init(level: Int, title: String, index: Int, slug: String = "") {
        self.level = level
        self.title = title
        self.index = index
        self.slug = slug
    }
}

/// Markdown -> HTML. Pure Swift, no AppKit, safe to call off the main thread.
///
/// The HTML is a complete page with an inline stylesheet; page geometry is
/// deliberately *not* in it (no `@page` rule) because the print info supplies
/// the margins and WebKit would otherwise apply both.
public enum MarkdownHTML {
    public enum Output: Sendable {
        /// The reader's PDF pipeline: private outline links mark headings.
        case pdf
        /// Interactive HTML for Finder's Quick Look: real heading anchors,
        /// passive Markdown content, and a smaller image budget.
        case preview
    }

    /// Decode file bytes as text. UTF-8 is the rule; a UTF-16 byte-order mark is
    /// honoured, and anything else is reported the way an unreadable PDF is.
    public static func decode(_ data: Data, url: URL) throws -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            if let text = String(data: data, encoding: .utf16) { return text }
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        throw NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileReadInapplicableStringEncodingError,
            userInfo: [
                NSURLErrorKey: url,
                NSLocalizedDescriptionKey:
                    "\(url.lastPathComponent) is not valid UTF-8 text."
            ]
        )
    }

    /// Convert Markdown to the `<body>` half of the page. `baseDirectory` is the
    /// Markdown file's folder: relative image references are resolved against it
    /// and inlined as data URIs, since the page is loaded from a string and the
    /// CSP blocks every other image source.
    ///
    /// Kept separate from `page(body:title:styling:)` so a style or size change
    /// can re-wrap the same body without reparsing the Markdown.
    ///
    /// The headings come back with it: the caller turns them into the rendered
    /// PDF's outline, using the anchors this adds to each one. So do the
    /// word-count statistics, which are counted from the same parse.
    ///
    /// Footnotes are two of the passes: their definitions come out of the text
    /// *before* it is parsed (see `MarkdownFootnotes`), and their references
    /// are rewritten in the tree before the headings are anchored, so that a
    /// footnote inside a heading is already a marker by the time the anchorer
    /// formats the heading's children.
    ///
    /// Bare web addresses become links (`MarkdownAutolinker`) in the body and
    /// in every note, after images are inlined and before the sanitiser.
    /// Headings are skipped only for iOS PDF output, where the outline anchor
    /// wraps their content and another link would break that anchor.
    ///
    /// `output` is `.pdf` for the reader. `.preview` is the Quick Look page:
    /// headings get plain `id`s without the private outline links, embedded
    /// HTML is shown as text after the sanitiser has removed what it removes
    /// everywhere, links keep only fragment, http(s) and mailto destinations,
    /// and the image budget is `previewImageBudget`.
    public static func body(fromMarkdown markdown: String,
                     baseDirectory: URL?,
                     output: Output = .pdf) -> (html: String,
                                                headings: [MarkdownHeading],
                                                stats: MarkdownStats) {
        body(fromMarkdown: markdown, baseDirectory: baseDirectory,
             imageBudget: output == .preview ? previewImageBudget : imageBudget,
             output: output)
    }

    /// How many bytes of image files one document may inline, the body and its
    /// notes together. The per-image cap alone lets twenty large screenshots
    /// build an HTML string of well over a hundred megabytes on every save;
    /// past this, an image keeps its `src` and the CSP leaves it blank, exactly
    /// as an image over the per-image cap does.
    static let imageBudget = 32 * 1024 * 1024

    /// The same for a Quick Look preview, which is built on every Space press
    /// in Finder and handed over as one in-memory HTML string.
    static let previewImageBudget = 8 * 1024 * 1024

    /// The same, with the budget spelled out, so a test can reach it with
    /// kilobytes rather than writing tens of megabytes of fixtures.
    static func body(fromMarkdown markdown: String,
                     baseDirectory: URL?,
                     imageBudget: Int,
                     output: Output = .pdf) -> (html: String,
                                                headings: [MarkdownHeading],
                                                stats: MarkdownStats) {
        let base = baseDirectory?.standardizedFileURL
        var imageBytesLeft = imageBudget
        // cmark normalises CRLF itself, but the two passes that run *before*
        // the parse (front matter, footnote definitions) split on "\n" and would
        // see a stray "\r" at the end of every line of a Windows-saved file: a
        // "---\r" fence that is not a fence, a "\r" line that is not blank, and
        // a footnote definition that swallows every paragraph after it.
        let markdown = markdown.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let notes = MarkdownFootnotes.extract(from: stripFrontMatter(markdown))
        var anchorer = HeadingAnchorer(includeOutlineLinks: output == .pdf)
        let linkHeadings = !anchorer.wrapsHeadingContent
        var document = Document(parsing: notes.text, options: [.disableSourcePosOpts])
        document = inliningImages(document, baseDirectory: base, bytesLeft: &imageBytesLeft)
        let unlinked = autolinked(&document, linkHeadings: linkHeadings)
        document = sanitised(document, output: output)

        // A document with no definitions cannot have a reference, so it is not
        // worth rebuilding its whole tree to find out.
        var referencer = MarkdownFootnotes.Referencer(slugs: notes.slugs)
        // A copy taken before it has seen anything, for the word count below.
        let countingReferencer = referencer
        if !notes.isEmpty, let rewritten = referencer.visit(document) as? Document {
            document = rewritten
        }

        // Only notes that were actually referenced are rendered, and in
        // reference order -- an unreferenced definition is dropped, the way
        // Pandoc and GitHub drop it.
        var rendered: [(slug: String, html: String)] = []
        var noteWords = 0
        for label in referencer.order {
            var note = Document(parsing: notes.bodies[label] ?? "",
                                options: [.disableSourcePosOpts])
            note = inliningImages(note, baseDirectory: base, bytesLeft: &imageBytesLeft)
            let unlinkedNote = autolinked(&note, linkHeadings: linkHeadings)
            note = sanitised(note, output: output)
            noteWords += statistics(of: unlinkedNote.map { sanitised($0, output: output) } ?? note).words
            rendered.append((notes.slugs[label] ?? label, HTMLFormatter.format(note)))
        }

        // Words are counted on the tree as it would be with no autolinks, so
        // the count is exactly what it was before addresses became links: a
        // link's text is a node of its own, and its smart punctuation has been
        // undone, and either could move a word boundary.
        var counted = document
        if var plain = unlinked.map({ sanitised($0, output: output) }) {
            var referencer = countingReferencer
            if !notes.isEmpty, let rewritten = referencer.visit(plain) as? Document {
                plain = rewritten
            }
            counted = plain
        }
        var stats = statistics(of: counted)
        stats.words += noteWords

        if let rewritten = anchorer.visit(document) as? Document {
            document = rewritten
        }
        let html = HTMLFormatter.format(document) + MarkdownFootnotes.notesSection(rendered)
        return (html, anchorer.headings, stats)
    }

    /// `bytesLeft` carries the document's image budget from the body into each
    /// of its notes, so the notes cannot each spend a fresh one.
    private static func inliningImages(_ document: Document, baseDirectory: URL?,
                                       bytesLeft: inout Int) -> Document {
        guard let baseDirectory else { return document }
        var inliner = ImageInliner(baseDirectory: baseDirectory, bytesLeft: bytesLeft)
        defer { bytesLeft = inliner.bytesLeft }
        return (inliner.visit(document) as? Document) ?? document
    }

    /// Links the bare web addresses in `document` (see `MarkdownAutolinker`).
    /// Runs before the sanitiser, so a new link's destination has its `"`
    /// turned into `%22` like any other, and a preview's content filter sees
    /// it as an ordinary http(s) link. Returns the tree as it was when
    /// anything was linked, for the word count, and nil when nothing was.
    private static func autolinked(_ document: inout Document, linkHeadings: Bool) -> Document? {
        var autolinker = MarkdownAutolinker(linkHeadings: linkHeadings)
        guard let linked = autolinker.visit(document) as? Document, autolinker.linkedAny else {
            return nil
        }
        let original = document
        document = linked
        return original
    }

    /// The sanitiser runs on every document. A preview then goes through the
    /// content filter as well, which sees what the sanitiser left: forbidden
    /// elements are already gone, so the filter has only passive HTML to show
    /// as text, and destinations already have `"` as `%22`.
    ///
    /// Internal rather than private so a test can hand it node types the
    /// pipeline's own parse never produces.
    static func sanitised(_ document: Document, output: Output) -> Document {
        var sanitiser = Sanitiser()
        let clean = (sanitiser.visit(document) as? Document) ?? document
        guard output == .preview else { return clean }
        var filter = PreviewContentFilter()
        return (filter.visit(clean) as? Document) ?? clean
    }

    /// Wrap a formatted body in the full page: charset, CSP, and the stylesheet
    /// for the current styling.
    ///
    /// `base-uri` and `form-action` do not fall back to `default-src`, so they
    /// are spelled out: a backstop for the sanitiser in Quick Look, whose web
    /// view has no navigation policy of Glassine's to refuse a form or a
    /// re-pointed link.
    ///
    /// `platformCSS` is an optional **third** layer, emitted after the style
    /// layer, for corrections a platform's *display* pipeline forces on the
    /// document. It exists for exactly one thing today: iOS inverts dark mode in
    /// sRGB (`255 - v`) where macOS inverts in linear light, so the near-white
    /// panel colours the Mac is calibrated for come out five levels off the page
    /// there. See `ReaderTheme.markdownPlatformCSS` in the iOS app.
    ///
    /// It goes **last, after the style layer**, because the style layer is where
    /// both the six built-ins and a user's own `.css` live — they share one slot
    /// (`MarkdownStyling.css`), and every built-in sets `--code-bg` itself, so a
    /// correction placed before it would be overridden by all six and correct
    /// nothing. The cost is that a custom stylesheet's own panel colour is
    /// overridden too on iOS; `!important` is its escape hatch.
    ///
    /// Passing nothing emits nothing — not an empty `<style>` — so the macOS
    /// output is byte-for-byte what it was before this parameter existed
    /// (`MarkdownHTMLSnapshotTests` is the guard).
    public static func page(body: String, title: String, styling: MarkdownStyling,
                            platformCSS: String? = nil) -> String {
        let platformLayer = platformCSS.map { "\n<style>\($0)</style>" } ?? ""
        return """
        <!DOCTYPE html>
        <html><head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" \
        content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; \
        base-uri 'none'; form-action 'none'">
        <title>\(escape(title))</title>
        <style>\(baseStyle(styling))</style>
        <style>\(styling.css)</style>\(platformLayer)
        </head><body>
        \(body)
        </body></html>
        """
    }

    // MARK: Front matter

    /// Drop a leading YAML front-matter block (`---` … `---` or `…`), which is
    /// metadata for other tools and reads as a horizontal rule otherwise.
    public static func stripFrontMatter(_ text: String) -> String {
        var body = text
        if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
        guard body.hasPrefix("---") else { return body }

        let lines = body.components(separatedBy: "\n")
        guard let first = lines.first,
              first.trimmingCharacters(in: .whitespaces) == "---" else { return body }
        for index in 1..<lines.count {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            if line == "---" || line == "..." {
                return lines[(index + 1)...].joined(separator: "\n")
            }
        }
        return body
    }

    // MARK: Statistics

    /// Words, counted over the document's plain text so that markup, URLs and
    /// image data never inflate the number.
    private static func statistics(of document: Document) -> MarkdownStats {
        var collector = TextCollector()
        collector.visit(document)
        var words = 0
        let text = collector.text
        #if canImport(Darwin)
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex,
                                 options: [.byWords, .localized]) { _, _, _, _ in
            words += 1
        }
        #else
        // Corelibs Foundation lacks .byWords. Count runs of Unicode letters
        // and numbers, keeping contractions together.
        var inWord = false
        for character in text {
            if character.isLetter || character.isNumber {
                if !inWord { words += 1 }
                inWord = true
            } else if character != "'" && character != "’" {
                inWord = false
            }
        }
        #endif
        return MarkdownStats(words: words)
    }

    /// Gathers the readable text: prose, inline code and code blocks.
    private struct TextCollector: MarkupWalker {
        var text = ""

        mutating func visitText(_ node: Text) { text += node.string + " " }
        mutating func visitInlineCode(_ node: InlineCode) { text += node.code + " " }
        mutating func visitCodeBlock(_ node: CodeBlock) { text += node.code + " " }
    }

    // MARK: Headings

    /// Adds an anchor carrying a private-scheme URL to each heading, and
    /// records the heading in the same pass so the numbering and the list
    /// can never drift apart. WebKit emits a link annotation for every `<a>`
    /// but no PDF outline, so those annotations are how the renderer learns
    /// where each heading landed. The anchor is styled invisible.
    ///
    /// The heading also gets a GitHub-style `id`, which is what makes a
    /// hand-written table of contents (`[Background](#background)`) work: WebKit
    /// turns a same-document fragment link into a real internal `GoTo`
    /// destination in the printed PDF, so the link is live in the reader
    /// without any annotation surgery. A fragment that matches no heading is
    /// simply dead, as it was before.
    ///
    /// A preview keeps the `id`s and leaves out the outline links, which only
    /// the PDF pipeline reads.
    private struct HeadingAnchorer: MarkupRewriter {
        let includeOutlineLinks: Bool
        /// iOS measures the wrapping anchor before printing. Only that output
        /// must skip heading autolinks, because nested links break the anchor.
        var wrapsHeadingContent: Bool {
            #if os(iOS)
            return includeOutlineLinks
            #else
            return false
            #endif
        }

        var headings: [MarkdownHeading] = []
        /// How many headings have already claimed each slug, so a repeated
        /// title becomes `slug-1`, `slug-2`, … the way GitHub numbers them.
        private var taken: [String: Int] = [:]
        /// Every id handed out so far. The count alone is not enough: "Notes",
        /// "Notes", "Notes 1" would give the last two the same `notes-1`, and a
        /// link to the third heading would land on the second.
        private var issued: Set<String> = []

        mutating func defaultVisit(_ markup: Markup) -> Markup? { rebuildingVisit(markup) }

        mutating func visitHeading(_ heading: Heading) -> Markup? {
            let index = headings.count
            let title = title(of: heading)
            let slug = slug(for: title)
            headings.append(MarkdownHeading(level: heading.level,
                                            title: title,
                                            index: index,
                                            slug: slug))
            let inner = heading.children.map { HTMLFormatter.format($0) }.joined()
            let level = heading.level
            let content: String
            if includeOutlineLinks {
                if wrapsHeadingContent {
                    // iOS measures this anchor's text and bounds before printing.
                    content = "<a class=\"fh\" href=\"glassine-outline://\(index)\">" + inner + "</a>"
                } else {
                    // A separate, nonempty marker gives WebKit printable link
                    // geometry even when the entire heading is another link.
                    // Absolute positioning keeps it at the first line without
                    // adding a wrap opportunity or giving an empty heading a line.
                    // The title's own links remain siblings.
                    content = "<a class=\"fh\" href=\"glassine-outline://\(index)\" "
                        + "aria-hidden=\"true\" style=\"position: absolute; width: 1pt; height: 1em;\">&#160;</a>" + inner
                }
            } else {
                content = inner
            }
            return HTMLBlock("<h\(level) id=\"\(slug)\">"
                             + content + "</h\(level)>\n")
        }

        /// GitHub's anchor slug: lower-cased, everything but letters, numbers,
        /// hyphens and underscores dropped, spaces turned into hyphens. Letters
        /// outside ASCII are kept, which is both what GitHub does and what an
        /// `id` allows.
        private mutating func slug(for title: String) -> String {
            var slug = ""
            for character in title.lowercased() {
                if character.isLetter || character.isNumber
                    || character == "-" || character == "_" {
                    slug.append(character)
                } else if character == " " {
                    slug.append("-")
                }
            }
            if slug.isEmpty { slug = "section" }
            // Number from this slug's own count, then keep going past any id a
            // differently titled heading has already taken.
            var used = taken[slug, default: 0]
            var id = used == 0 ? slug : "\(slug)-\(used)"
            while issued.contains(id) {
                used += 1
                id = "\(slug)-\(used)"
            }
            taken[slug] = used + 1
            issued.insert(id)
            return id
        }

        /// The bookmark's label. Not `heading.plainText`: that reads an
        /// `InlineHTML` node out as its raw markup, and a footnote reference in
        /// a heading is exactly such a node by the time this runs. The marker
        /// belongs in the page, not in the outline, so it is skipped.
        private func title(of heading: Heading) -> String {
            var collector = TitleCollector()
            collector.visit(heading)
            return collector.text.trimmingCharacters(in: .whitespaces)
        }

        private struct TitleCollector: MarkupWalker {
            var text = ""

            mutating func visitText(_ node: Text) { text += node.string }
            mutating func visitInlineCode(_ node: InlineCode) { text += node.code }
            mutating func visitSoftBreak(_ node: SoftBreak) { text += " " }
            mutating func visitLineBreak(_ node: LineBreak) { text += " " }
        }
    }

    // MARK: Images

    // Kept available on Apple platforms too so the same table is tested everywhere.
    static func portableImageMIMEType(forExtension ext: String) -> String? {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "bmp": return "image/bmp"
        case "ico": return "image/x-icon"
        case "avif": return "image/avif"
        default: return nil
        }
    }

    private static func imageMIMEType(forExtension ext: String) -> String? {
        #if canImport(UniformTypeIdentifiers)
        guard let type = UTType(filenameExtension: ext),
              type.conforms(to: .image) || type.conforms(to: .pdf) else { return nil }
        return type.preferredMIMEType
        #else
        return portableImageMIMEType(forExtension: ext)
        #endif
    }

    /// Rewrites relative image sources that point inside the document's own
    /// folder into `data:` URIs. Remote sources are left alone and the CSP then
    /// keeps them from loading, so a render never touches the network.
    ///
    /// In a Finder preview the sandbox grants the extension the Markdown file
    /// alone, so a sibling image normally fails to open and falls back to its
    /// alt text. The checks below are defence in depth for whatever access a
    /// host does grant, not the everyday path there.
    private struct ImageInliner: MarkupRewriter {
        let baseDirectory: URL
        /// Refuse to inline anything huge: it would bloat the HTML and stall
        /// the render for no reading benefit.
        static let sizeCap = 8 * 1024 * 1024
        /// What is left of the document-wide budget. An image that does not fit
        /// in it is skipped, but a smaller one later in the document can still
        /// be inlined; an image used twice is in the HTML twice, so it counts
        /// twice.
        var bytesLeft: Int

        mutating func defaultVisit(_ markup: Markup) -> Markup? { rebuildingVisit(markup) }

        mutating func visitImage(_ image: Image) -> Markup? {
            guard let source = image.source, !source.isEmpty else { return image }
            if let url = URL(string: source), url.scheme != nil { return image }
            // `URL(string:)` also gives nil for an address it cannot parse,
            // which must not be taken for a path: Foundation stops the process
            // when one starting `http://` or `https://` is made a file URL
            // (in a program linked against an SDK before macOS 26).
            guard !Self.startsWithScheme(source) else { return image }

            let relative = source.removingPercentEncoding ?? source
            // Decoding can uncover one too. Only the web schemes here: a colon
            // written `%3A` is how a file called `fig:1.png` is named.
            guard !Self.isWebAddress(relative) else { return image }
            #if os(Windows)
            // Reject rooted, UNC and drive-qualified paths before any file lookup.
            guard !relative.hasPrefix("/"), !relative.hasPrefix("\\"),
                  !relative.contains(":") else { return image }
            // Windows allows a path 32,767 characters, and Foundation stops
            // the process on a longer one instead of reporting it missing.
            guard baseDirectory.path.utf16.count + relative.utf16.count < 32_000
            else { return image }
            #endif
            // Symlinks resolved on both sides: "../../secret.png" is not ours to
            // inline, and neither is "link.png" when the link points out of the
            // folder. (Resolving both also keeps /tmp and /private/tmp agreeing.)
            let folder = baseDirectory.resolvingSymlinksInPath()
            let resolved = URL(fileURLWithPath: relative, relativeTo: baseDirectory)
                .standardizedFileURL.resolvingSymlinksInPath()
            #if os(Windows)
            // File system paths can use backslashes on Windows.
            let components = folder.pathComponents
            guard !components.isEmpty, resolved.pathComponents.starts(with: components)
            else { return image }
            #else
            guard resolved.path.hasPrefix(folder.path + "/") else { return image }
            #endif

            let limit = min(Self.sizeCap, bytesLeft)
            // Only a regular file, and only something WebKit can draw in an
            // <img>: any image type, and PDF, which pandoc and LaTeX workflows
            // use for figures and which WebKit on Apple platforms renders
            // inline.
            guard let values = try? resolved.resourceValues(
                      forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize, size <= limit,
                  let mime = MarkdownHTML.imageMIMEType(forExtension: resolved.pathExtension),
                  let file = try? FileHandle(forReadingFrom: resolved)
            else { return image }
            defer { try? file.close() }
            // A bounded read, checked again: the file can have grown since the
            // size was read, and must not be pulled in whole if it has.
            let data: Data
            do { data = try file.read(upToCount: limit + 1) ?? Data() } catch { return image }
            guard data.count <= limit else { return image }

            // What was read, not what the size said.
            bytesLeft -= data.count
            var copy = image.detached
            copy.source = "data:\(mime);base64,\(data.base64EncodedString())"
            return copy
        }

        /// Whether `source` is written as an address: a letter, then letters,
        /// digits, `+`, `-` or `.`, then a colon.
        private static func startsWithScheme(_ source: String) -> Bool {
            let scheme = source.utf8.prefix {
                (0x61...0x7A).contains($0 | 0x20) || (0x30...0x39).contains($0)
                    || $0 == UInt8(ascii: "+") || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: ".")
            }
            guard let first = scheme.first, (0x61...0x7A).contains(first | 0x20),
                  scheme.endIndex < source.utf8.endIndex else { return false }
            return source.utf8[scheme.endIndex] == UInt8(ascii: ":")
        }

        /// Whether `path` is an http or https address, past any leading
        /// spaces and control characters.
        private static func isWebAddress(_ path: String) -> Bool {
            let start = String(path.unicodeScalars.drop { $0.value <= 0x20 }.prefix(6)).lowercased()
            return start.hasPrefix("http:") || start == "https:"
        }
    }

    // MARK: Sanitising

    /// What the Markdown is not allowed to do to the renderer.
    ///
    /// Raw HTML passes through the formatter verbatim, which is what CommonMark
    /// promises, and the page's CSP plus the disabled script engine make almost
    /// all of it harmless. Three things slip past a CSP because they are not
    /// subresource loads: `<meta http-equiv="refresh">` (a navigation, so a
    /// network request to wherever the file says, with the reader's IP), `<base>`
    /// (rewrites every relative link) and `<link>` (prefetch hints). None has a
    /// rendering purpose in a Markdown body, so they are cut out of every raw
    /// HTML node; `<script>`, `<iframe>`, `<object>` and `<embed>` go with them
    /// as belt and braces. The printers also refuse every navigation but their
    /// own load, so this is the second of two locks.
    ///
    /// Two smaller things, for correctness rather than safety: a link to the
    /// renderer's private `glassine-outline://` scheme would move a bookmark
    /// (`applyOutline` reads those annotations back), so it becomes plain text,
    /// and a raw-HTML tag that names the scheme is cut out; and the formatter
    /// writes link and image attributes unescaped, so a `"` in a destination,
    /// source, title or code-fence language is neutralised here, where the
    /// tree still knows which string is which.
    ///
    /// Node types it does not know are not passed through: see
    /// `failClosedVisit`.
    private struct Sanitiser: MarkupRewriter {

        mutating func defaultVisit(_ markup: Markup) -> Markup? { failClosedVisit(markup) }

        mutating func visitHTMLBlock(_ html: HTMLBlock) -> Markup? {
            RawHTMLScanner.stripped(html.rawHTML).map { HTMLBlock($0) }
        }

        mutating func visitInlineHTML(_ inlineHTML: InlineHTML) -> Markup? {
            RawHTMLScanner.stripped(inlineHTML.rawHTML).map { InlineHTML($0) }
        }

        mutating func visitLink(_ link: Link) -> Markup? {
            if let destination = link.destination,
               destination.lowercased().hasPrefix("glassine-outline:") {
                return Text(link.plainText)
            }
            var copy = link.detached
            copy.destination = link.destination?.replacingOccurrences(of: "\"", with: "%22")
            return defaultVisit(copy)
        }

        mutating func visitImage(_ image: Image) -> Markup? {
            var copy = image.detached
            copy.source = image.source?.replacingOccurrences(of: "\"", with: "%22")
            copy.title = image.title?.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "\"", with: "&quot;")
            return copy
        }

        mutating func visitCodeBlock(_ codeBlock: CodeBlock) -> Markup? {
            guard let language = codeBlock.language else { return codeBlock }
            var copy = codeBlock.detached
            copy.language = String(language.filter {
                $0.isASCII && ($0.isLetter || $0.isNumber || "_+#.-".contains($0))
            })
            if copy.language?.isEmpty == true { copy.language = nil }
            return copy
        }
    }

    /// Quick Look is an interactive browser surface, so a preview goes further
    /// than the sanitiser: Markdown formatting is kept, but embedded HTML is
    /// rendered as text. Runs after the `Sanitiser`, so `<script>`, `<iframe>`
    /// and the rest are already gone rather than shown; generated footnote and
    /// heading HTML is added after this pass. The page's CSP is a second layer
    /// that blocks scripts, remote resources and embedded documents.
    ///
    /// Code-fence languages are left to the sanitiser, which already reduces
    /// them to characters that are safe in a class attribute.
    private struct PreviewContentFilter: MarkupRewriter {
        /// The sanitiser has already removed every node type it does not
        /// know; this one refuses them too, so it is safe on its own.
        mutating func defaultVisit(_ markup: Markup) -> Markup? { failClosedVisit(markup) }

        mutating func visitHTMLBlock(_ block: HTMLBlock) -> Markup? {
            let raw = block.rawHTML.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.hasPrefix("<!--"), raw.hasSuffix("-->") { return nil }
            return CodeBlock(block.rawHTML)
        }

        /// A bare formatting tag: no attributes, so nowhere for a handler or a
        /// URL to hide. Anything else inline is shown as the text it was.
        private static let passiveTag =
            #"^</?(br|sup|sub|u|b|i|em|strong|s|kbd|mark|small)\s*/?>$"#

        /// The closing tag of an element the sanitiser removes. Inline, the
        /// parser hands over `<script>` and `</script>` as separate nodes; the
        /// sanitiser drops the opening one, and the reader keeps the closing
        /// one as an inert tag. Shown as text it would be a stray
        /// `</script>` in the preview, so it goes with its opening tag.
        private static let removedClosingTag =
            #"^<\s*/\s*(script|iframe|object|embed)\s*>$"#

        mutating func visitInlineHTML(_ inline: InlineHTML) -> Markup? {
            let raw = inline.rawHTML.trimmingCharacters(in: .whitespacesAndNewlines)
            // A comment is invisible in the reader and stays invisible here,
            // whether it sits on its own line (an HTML block) or mid-sentence.
            if raw.hasPrefix("<!--"), raw.hasSuffix("-->") { return nil }
            if raw.range(of: Self.removedClosingTag,
                         options: [.regularExpression, .caseInsensitive]) != nil {
                return nil
            }
            if raw.range(of: Self.passiveTag,
                         options: [.regularExpression, .caseInsensitive]) != nil {
                return InlineHTML(raw.lowercased())
            }
            return Text(inline.rawHTML)
        }

        /// Fragment, web and mail links only; anything else (a relative file,
        /// `file:`, `javascript:`) keeps its text and loses its destination.
        /// The destination is HTML-escaped here because the formatter writes
        /// it unescaped; the sanitiser has already turned `"` into `%22`, which
        /// this leaves alone, so nothing is escaped twice.
        mutating func visitLink(_ link: Link) -> Markup? {
            guard var copy = defaultVisit(link) as? Link else { return link }
            let scheme = link.destination.flatMap { URL(string: $0)?.scheme?.lowercased() } ?? ""
            if let destination = link.destination,
               destination.hasPrefix("#") || ["https", "http", "mailto"].contains(scheme) {
                copy.destination = escape(destination)
            } else {
                copy.destination = nil
            }
            return copy
        }

        mutating func visitImage(_ image: Image) -> Markup? {
            // Unavailable local assets and blocked remote images still have an
            // accessible, readable label instead of an unexplained empty box.
            let label = image.plainText.isEmpty ? "Image" : image.plainText
            // The inliner also produces application/pdf: WebKit paints PDF
            // figures in <img>. Compare the media type before any parameters
            // or payload so similar-looking application types stay blocked.
            let mediaType = image.source?.prefix { $0 != ";" && $0 != "," }.lowercased() ?? ""
            guard let source = image.source,
                  mediaType.hasPrefix("data:image/") || mediaType == "data:application/pdf" else {
                return Text("[\(label)]")
            }
            return InlineHTML("<img src=\"\(escape(source))\" alt=\"\(escape(label))\" />")
        }
    }

    /// The node types the two rewriters above let through: those whose HTML
    /// `HTMLFormatter` escapes, and those they rewrite themselves (raw HTML,
    /// links, images, code blocks). Everything else -- `^[text](attributes)`,
    /// which cmark parses with no extension and the formatter writes into a
    /// span with only `"` changed; symbol links, whose destination it writes
    /// raw; block directives, Doxygen commands, custom nodes, and whatever a
    /// later swift-markdown adds -- is refused rather than trusted.
    ///
    /// `BlockQuote` is safe only because the formatter is never given
    /// `.parseAsides`, which would write the aside's kind unescaped.
    fileprivate static func passesThrough(_ markup: Markup) -> Bool {
        switch markup {
        case is Document, is Paragraph, is Heading, is BlockQuote, is ThematicBreak,
             is ListItem, is OrderedList, is UnorderedList,
             is Table, is Table.Head, is Table.Body, is Table.Row, is Table.Cell,
             is CodeBlock, is HTMLBlock,
             is Text, is Emphasis, is Strong, is Strikethrough, is InlineCode, is InlineHTML,
             is LineBreak, is SoftBreak, is Link, is Image:
            return true
        default:
            return false
        }
    }

    /// Raw HTML with the forbidden elements cut out (see `Sanitiser`), in one
    /// linear pass over the bytes. Every delimiter it looks for is ASCII, so
    /// cutting at them never splits a UTF-8 sequence.
    ///
    /// A tag runs from a `<` to the first `>` after it, or to the end of the
    /// node if there is none, and is forbidden if *any* `<` inside it starts a
    /// forbidden name. Removing whole tags this way is what keeps the pieces
    /// around a removed one from joining into a new one: `<me<link>ta …>` is
    /// one tag, `<me<link>`, and goes as a whole, leaving `ta …>` as text. A
    /// browser reads that input the same way (a tag named `me<link`), so
    /// nothing it would have shown as markup is lost.
    ///
    /// A forbidden tag with no `>` takes the rest of the node with it;
    /// otherwise the browser would close it with the `>` of whatever markup
    /// follows the node.
    enum RawHTMLScanner {
        /// Void elements: the tag alone.
        private static let voidNames = ["meta", "link", "base"].map { Array($0.utf8) }
        /// Container elements: through their closing tag, or to the end of
        /// the node if it never closes.
        private static let containerNames = ["script", "iframe", "object", "embed"].map { Array($0.utf8) }

        private static let lt = UInt8(ascii: "<"), gt = UInt8(ascii: ">")

        /// `raw` as it is when nothing is removed, nil when nothing but
        /// whitespace is left.
        static func stripped(_ raw: String) -> String? {
            let bytes = Array(raw.utf8)
            var kept: [UInt8] = []
            var removedAny = false
            var copied = 0
            var index = 0
            while let open = bytes[index...].firstIndex(of: lt) {
                let end = bytes[(open + 1)...].firstIndex(of: gt).map { $0 + 1 } ?? bytes.count
                var cut: Int?
                if let element = forbiddenElement(in: bytes, from: open, to: end) {
                    cut = element.container
                        ? closingTagEnd(of: element.name, in: bytes, from: end) ?? bytes.count
                        : end
                } else if namesOutlineScheme(bytes[open..<end]) {
                    cut = end
                }
                if let cut {
                    kept.append(contentsOf: bytes[copied..<open])
                    copied = cut
                    removedAny = true
                }
                index = cut ?? end
            }
            guard removedAny else { return raw }
            kept.append(contentsOf: bytes[copied...])
            let cleaned = String(decoding: kept, as: UTF8.self)
            return cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : cleaned
        }

        /// The first forbidden element started by a `<` in `bytes[start..<end]`.
        /// Whitespace between the `<` and the name is allowed, as it always
        /// was here, though a browser would not read that as a tag; the name
        /// must end at a byte that is not part of a word, like the `\b` of
        /// the expression this replaced (so `<metadata>` and `<links/>` pass).
        /// Closing tags are left alone: inert, and the preview filter looks
        /// for them.
        private static func forbiddenElement(in bytes: [UInt8], from start: Int,
                                             to end: Int) -> (name: [UInt8], container: Bool)? {
            for position in start..<end where bytes[position] == lt {
                var cursor = position + 1
                while cursor < end, isSpace(bytes[cursor]) { cursor += 1 }
                for (names, container) in [(voidNames, false), (containerNames, true)] {
                    for name in names where hasName(name, in: bytes, at: cursor) {
                        let after = cursor + name.count
                        if after == bytes.count || !isWordByte(bytes[after]) {
                            return (name, container)
                        }
                    }
                }
            }
            return nil
        }

        /// Just past the first `</name>` at or after `start` (whitespace
        /// allowed around the slash and before the `>`), or nil.
        private static func closingTagEnd(of name: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
            var index = start
            while index < bytes.count, let open = bytes[index...].firstIndex(of: lt) {
                var cursor = open + 1
                while cursor < bytes.count, isSpace(bytes[cursor]) { cursor += 1 }
                index = cursor
                guard cursor < bytes.count, bytes[cursor] == UInt8(ascii: "/") else { continue }
                cursor += 1
                while cursor < bytes.count, isSpace(bytes[cursor]) { cursor += 1 }
                guard hasName(name, in: bytes, at: cursor) else { continue }
                cursor += name.count
                while cursor < bytes.count, isSpace(bytes[cursor]) { cursor += 1 }
                if cursor < bytes.count, bytes[cursor] == gt { return cursor + 1 }
            }
            return nil
        }

        private static func hasName(_ name: [UInt8], in bytes: [UInt8], at index: Int) -> Bool {
            guard index + name.count <= bytes.count else { return false }
            for offset in 0..<name.count where bytes[index + offset] | 0x20 != name[offset] {
                return false
            }
            return true
        }

        private static func isSpace(_ byte: UInt8) -> Bool {
            byte == 0x20 || (0x09...0x0D).contains(byte)
        }

        /// A byte of a non-ASCII character counts as part of a word: a
        /// browser would keep it in the tag name.
        private static func isWordByte(_ byte: UInt8) -> Bool {
            byte >= 0x80 || byte == UInt8(ascii: "_")
                || (0x30...0x39).contains(byte) || (0x61...0x7A).contains(byte | 0x20)
        }

        // MARK: The outline scheme

        private static let outlineScheme = Array("glassine-outline:".utf8)

        /// Whether a tag names the private outline scheme anywhere, read the
        /// way a browser reads an attribute value: character references
        /// decoded, tabs and line breaks dropped (a URL parser drops them),
        /// letters in either case. Any attribute counts, which is more than
        /// needs to go and harmless.
        private static func namesOutlineScheme(_ tag: ArraySlice<UInt8>) -> Bool {
            var decoded: [UInt8] = []
            decoded.reserveCapacity(tag.count)
            var index = tag.startIndex
            while index < tag.endIndex {
                var byte = tag[index]
                index += 1
                if byte == UInt8(ascii: "&"), let reference = characterReference(in: tag, at: index) {
                    // Only ASCII can spell the scheme; anything else just
                    // has to break a match.
                    byte = reference.scalar.isASCII ? UInt8(reference.scalar.value) : 0x80
                    index = reference.next
                }
                if byte == 0x09 || byte == 0x0A || byte == 0x0D { continue }
                decoded.append((0x41...0x5A).contains(byte) ? byte | 0x20 : byte)
            }
            guard decoded.count >= outlineScheme.count else { return false }
            for start in 0...(decoded.count - outlineScheme.count)
            where decoded[start..<start + outlineScheme.count].elementsEqual(outlineScheme) {
                return true
            }
            return false
        }

        /// The character reference whose body starts at `index`, just past
        /// the `&`: numeric, with or without its `;`, or one of the few named
        /// ones that spell an ASCII character of the scheme or one a URL
        /// parser drops. Anything else leaves the `&` as a literal.
        private static func characterReference(in tag: ArraySlice<UInt8>,
                                               at index: Int) -> (scalar: Unicode.Scalar, next: Int)? {
            guard index < tag.endIndex else { return nil }
            if tag[index] == UInt8(ascii: "#") {
                var cursor = index + 1
                let hex = cursor < tag.endIndex && tag[cursor] | 0x20 == UInt8(ascii: "x")
                if hex { cursor += 1 }
                var value: UInt32 = 0
                let digitsStart = cursor
                while cursor < tag.endIndex, let digit = digitValue(tag[cursor], hex: hex) {
                    value = min(value * (hex ? 16 : 10) + digit, 0x110000)
                    cursor += 1
                }
                guard cursor > digitsStart else { return nil }
                if cursor < tag.endIndex, tag[cursor] == UInt8(ascii: ";") { cursor += 1 }
                return (Unicode.Scalar(value) ?? "\u{FFFD}", cursor)
            }
            for (name, scalar) in [("colon;", ":"), ("Tab;", "\t"), ("NewLine;", "\n")] as [(String, Unicode.Scalar)] {
                let spelled = Array(name.utf8)
                if index + spelled.count <= tag.endIndex,
                   tag[index..<index + spelled.count].elementsEqual(spelled) {
                    return (scalar, index + spelled.count)
                }
            }
            return nil
        }

        private static func digitValue(_ byte: UInt8, hex: Bool) -> UInt32? {
            switch byte {
            case 0x30...0x39: return UInt32(byte - 0x30)
            case 0x61...0x66 where hex: return UInt32(byte - 0x61 + 10)
            case 0x41...0x46 where hex: return UInt32(byte - 0x41 + 10)
            default: return nil
            }
        }
    }

    // MARK: Template

    /// Internal rather than private so `MarkdownPreview` escapes its outline
    /// with the same rules.
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// The base layer: page structure and the mechanics of lists, checkboxes,
    /// tables, code and the outline anchor, all expressed through CSS
    /// variables. The style layer that follows it -- a built-in below, or a
    /// custom `.css` file used verbatim -- only has to set those variables.
    ///
    /// Every colour is chosen for how it looks *after* the reader's dark-mode
    /// filter (invert + 180° hue = a luminance flip). The inversion happens in
    /// *linear* light, which magnifies whatever is not pure white: #FAFAFA
    /// comes back as the dark gray a code block wants, but a whole page of
    /// #FFFDF8 comes back as a visible brown slab. So panels may be off-white
    /// and `--paper` may not: it stays #FFFFFF in every built-in style, and a
    /// custom style that tints it will see that tint in dark mode.
    private static func baseStyle(_ styling: MarkdownStyling) -> String {
        let geometry: String
        switch styling.layout {
        case .continuous: geometry = continuousGeometry
        case .pages:
            geometry = styling.carriesHeadings ? pagedGeometry : pagedGeometryWithoutCarryOver
        }
        return """
        :root {
          --body-font: ui-serif, "New York", Georgia, serif;
          --heading-font: var(--body-font);
          --mono-font: ui-monospace, "SF Mono", Menlo, monospace;
          --body-size: \(styling.size)pt;
          --line-height: 1.5;
          --paragraph-gap: 8pt;
          --text: #000000;
          --muted: #444444;
          --rule: #D0D0D0;
          --code-bg: #FAFAFA;
          --code-border: #E0E0E0;
          --th-bg: #F5F5F5;
          --link: #0B57D0;
          --paper: #FFFFFF;
        }
        html { -webkit-print-color-adjust: exact; }
        body {
          font-family: var(--body-font);
          font-size: var(--body-size);
          line-height: var(--line-height);
          color: var(--text);
          background: var(--paper);
          margin: 0;
          word-wrap: break-word;
        }
        h1, h2, h3, h4, h5, h6 {
          font-family: var(--heading-font);
          font-weight: 600;
          line-height: 1.25;
          margin: 14pt 0 6pt;
        }
        h1 { font-size: calc(var(--body-size) * 1.8); margin-top: 0; }
        h2 { font-size: calc(var(--body-size) * 1.35); }
        h3 { font-size: calc(var(--body-size) * 1.15); }
        h4, h5, h6 { font-size: var(--body-size); }
        p { margin: 0 0 var(--paragraph-gap); orphans: 2; widows: 2; }
        a { color: var(--link); text-decoration: none; }
        /* The private outline anchor must not change the heading's colours;
           this rule has to come after the one above to win. */
        a.fh { color: inherit; text-decoration: none; }
        /* Footnotes: a superscript marker in the prose, and the notes
           themselves in an ordered list after a rule at the end. */
        sup.fnref { font-size: 0.75em; line-height: 0; vertical-align: super; }
        section.footnotes { margin-top: 24pt; font-size: 0.9em; }
        section.footnotes ol { padding-left: 1.5em; }
        section.footnotes li { margin-bottom: 6pt; }
        a.fnback { margin-left: 0.3em; }
        ul, ol { margin: 0 0 var(--paragraph-gap); padding-left: 20pt; }
        li { margin: 0 0 2pt; }
        li > ul, li > ol { margin-top: 2pt; }
        li > ul:last-child, li > ol:last-child { margin-bottom: 0; }
        /* swift-markdown's HTMLFormatter wraps every list item's text in a <p>,
           even in a tight list, so item spacing has to come off the paragraph
           and a task item's text has to be pulled back inline beside its box. */
        li > p { margin: 0 0 2pt; }
        li > p:last-child { margin-bottom: 0; }
        input[type="checkbox"] + p { display: inline; }
        code {
          font-family: var(--mono-font);
          font-size: calc(var(--body-size) * 0.87);
          background: var(--code-bg);
          border: 1px solid var(--code-border);
          border-radius: 3px;
          padding: 0 2px;
        }
        pre {
          font-family: var(--mono-font);
          font-size: calc(var(--body-size) * 0.82);
          line-height: 1.35;
          background: var(--code-bg);
          border: 1px solid var(--code-border);
          border-radius: 4px;
          padding: 6pt 8pt;
          margin: 0 0 var(--paragraph-gap);
          white-space: pre-wrap;
          overflow-wrap: anywhere;
        }
        pre code { background: none; border: 0; padding: 0; font-size: inherit; }
        blockquote {
          margin: 0 0 var(--paragraph-gap);
          padding-left: 10pt;
          border-left: 3px solid var(--rule);
          color: var(--muted);
        }
        table {
          border-collapse: collapse;
          font-size: calc(var(--body-size) * 0.91);
          margin: 0 0 var(--paragraph-gap);
          width: 100%;
        }
        th, td { border: 1px solid var(--rule); padding: 3pt 5pt; text-align: left; vertical-align: top; }
        th { background: var(--th-bg); font-weight: 600; }
        img { max-width: 100%; }
        /* Remote images are blocked by the CSP; hide the empty box too. */
        img[src^="http"] { display: none; }
        hr { border: 0; border-top: 1px solid var(--rule); margin: 12pt 0; }
        del { text-decoration: line-through; }
        input[type="checkbox"] {
          -webkit-appearance: none;
          appearance: none;
          width: 9pt;
          height: 9pt;
          border: 1px solid var(--muted);
          border-radius: 2px;
          vertical-align: -1px;
          margin: 0 4px 0 0;
        }
        input[type="checkbox"]:checked {
          background: var(--muted);
          border-color: var(--muted);
        }
        li:has(> input[type="checkbox"]) { list-style: none; margin-left: -14pt; }
        \(geometry)
        """
    }

    /// Real pages: margins come from NSPrintInfo, so the document has no page
    /// box of its own -- only the rules that keep blocks from being split.
    /// Assembled from three pieces so the variant without the heading
    /// carry-over shares the other two, and the assembled text is exactly the
    /// single block it used to be (`MarkdownHTMLSnapshotTests` is the guard).
    private static let pagedGeometry =
        headingBreakRules + "\n" + headingCarryOver + "\n" + blockBreakRules

    /// Real pages without the keep-with-next hack: what `MarkdownStyling`'s
    /// `carriesHeadings = false` asks for. See `paginatedWithoutCarryOver`.
    private static let pagedGeometryWithoutCarryOver =
        headingBreakRules + "\n" + blockBreakRules

    private static let headingBreakRules = """
    h1, h2, h3, h4, h5, h6 {
      break-after: avoid;
      page-break-after: avoid;
      break-inside: avoid;
    }
    """

    private static let headingCarryOver = """
    /* WebKit ignores break-after: avoid when the next block is itself
       unbreakable, which leaves headings stranded at the foot of a page.
       Giving the heading an invisible tail that is taller than a line, then
       pulling it back with a negative margin, makes the heading box too tall
       to fit there and carries it over with its content. */
    h1::after, h2::after, h3::after, h4::after, h5::after, h6::after {
      content: "";
      display: block;
      height: 72pt;
      margin-bottom: -72pt;
    }
    """

    private static let blockBreakRules =
        "pre, tr { break-inside: avoid; page-break-inside: avoid; }"

    /// One tall page: printed with no margins at all, so the inch of white
    /// space has to be padding on the body -- where it is also part of the
    /// scrollHeight the renderer measures. Nothing breaks, so none of the
    /// keep-together rules apply.
    private static let continuousGeometry = "body { padding: 72pt; }"

    // MARK: Built-in styles

    /// The style layer for a built-in id; an unknown id falls back to the
    /// default. Each one sets the base layer's variables and adds only the few
    /// rules that give it its character.
    public static func builtInStyle(_ id: String) -> String {
        switch id {
        case "modern": return modernStyle
        case "github": return githubStyle
        case "antique": return antiqueStyle
        case "ink": return inkStyle
        case "academic": return academicStyle
        default: return manuscriptStyle
        }
    }

    /// New York on white: the base layer's own defaults, spelled out so the
    /// preset does not drift if those change.
    private static let manuscriptStyle = """
    :root {
      --body-font: ui-serif, "New York", Georgia, serif;
      --heading-font: var(--body-font);
      --line-height: 1.5;
      --paragraph-gap: 8pt;
    }
    """

    private static let modernStyle = """
    :root {
      --body-font: -apple-system, system-ui, "Helvetica Neue", sans-serif;
      --heading-font: var(--body-font);
      --line-height: 1.72;
      --paragraph-gap: 11pt;
      --muted: #55595E;
      --rule: #E2E2E2;
      --code-bg: #FAFAFA;
      --code-border: #EBEBEB;
      --th-bg: #FAFAFA;
    }
    h1, h2, h3 { font-weight: 300; letter-spacing: -0.015em; margin-top: 20pt; }
    h1 { font-size: calc(var(--body-size) * 2.1); }
    h2 { font-size: calc(var(--body-size) * 1.5); }
    h3 { font-size: calc(var(--body-size) * 1.2); }
    h4, h5, h6 { font-weight: 600; letter-spacing: 0.02em; }
    blockquote { border-left-width: 2px; padding-left: 12pt; font-style: italic; }
    hr { margin: 20pt 0; }
    th, td { padding: 5pt 7pt; }
    """

    private static let githubStyle = """
    :root {
      --body-font: -apple-system, system-ui, "Helvetica Neue", Arial, sans-serif;
      --heading-font: var(--body-font);
      --line-height: 1.55;
      --paragraph-gap: 10pt;
      --muted: #57606A;
      --rule: #D8DEE4;
      --code-bg: #F6F8FA;
      --code-border: #EAEEF2;
      --th-bg: #F6F8FA;
    }
    h1, h2 { border-bottom: 1px solid var(--rule); padding-bottom: 4pt; }
    h1 { font-size: calc(var(--body-size) * 1.9); }
    h2 { font-size: calc(var(--body-size) * 1.45); margin-top: 18pt; }
    code { border: 0; border-radius: 6px; padding: 1px 4px; }
    pre { border-radius: 6px; padding: 8pt 10pt; }
    blockquote { border-left: 4px solid var(--rule); padding-left: 12pt; }
    table { width: auto; }
    th, td { padding: 4pt 7pt; }
    """

    private static let antiqueStyle = """
    :root {
      --body-font: Baskerville, "Libre Baskerville", Georgia, serif;
      --heading-font: var(--body-font);
      --line-height: 1.62;
      --paragraph-gap: 9pt;
      --text: #17130C;
      --muted: #4A4033;
      --rule: #DCD2BE;
      --code-bg: #FBF7EE;
      --code-border: #E7DECB;
      --th-bg: #FAF5E9;
    }
    body { font-variant-numeric: oldstyle-nums; }
    h1 {
      text-align: center;
      font-weight: 400;
      font-size: calc(var(--body-size) * 2);
      letter-spacing: 0.02em;
      margin-bottom: 14pt;
    }
    h2 { font-weight: 400; font-size: calc(var(--body-size) * 1.4); }
    h3 { font-style: italic; font-weight: 400; }
    blockquote { font-style: italic; }
    """

    private static let inkStyle = """
    :root {
      --body-font: "Iowan Old Style", Palatino, "Times New Roman", Times, serif;
      --heading-font: var(--body-font);
      --line-height: 1.3;
      --paragraph-gap: 7pt;
      --text: #000000;
      --muted: #2E2E2E;
      --rule: #A8A8A8;
      --code-bg: #F7F7F7;
      --code-border: #DCDCDC;
      --th-bg: #F7F7F7;
    }
    h1, h2, h3, h4, h5, h6 {
      font-variant-caps: small-caps;
      letter-spacing: 0.07em;
      font-weight: 600;
    }
    /* Rules hang off the headings rather than sitting between paragraphs. */
    h1 {
      font-size: calc(var(--body-size) * 1.55);
      border-bottom: 1.5pt solid var(--text);
      padding-bottom: 3pt;
      margin-bottom: 9pt;
    }
    h2 {
      font-size: calc(var(--body-size) * 1.2);
      border-bottom: 0.5pt solid var(--rule);
      padding-bottom: 2pt;
    }
    h3 { font-size: var(--body-size); }
    blockquote { border-left-width: 2px; }
    """

    private static let academicStyle = """
    :root {
      --body-font: "Times New Roman", Times, serif;
      --heading-font: "Times New Roman", Times, serif;
      --line-height: 1.5;
      --paragraph-gap: 0pt;
      --rule: #C4C4C4;
    }
    /* Indent-led paragraphs: no gap between them, so every other block has to
       supply its own breathing room. */
    p { text-indent: 1.4em; }
    ul, ol, pre, blockquote, table { margin-top: 8pt; margin-bottom: 8pt; }
    h1, h2, h3, h4, h5, h6 { margin: 16pt 0 7pt; }
    h1 {
      text-align: center;
      font-size: calc(var(--body-size) * 1.4);
      font-weight: 700;
      margin-bottom: 12pt;
    }
    h2 { font-size: calc(var(--body-size) * 1.15); }
    h3 { font-size: var(--body-size); font-style: italic; font-weight: 400; }
    h1 + p, h2 + p, h3 + p, h4 + p, h5 + p, h6 + p { text-indent: 0; }
    li > p, blockquote p, td p, th p { text-indent: 0; }
    blockquote {
      margin-left: 18pt;
      padding-left: 0;
      border-left: 0;
      font-size: calc(var(--body-size) * 0.95);
      color: var(--text);
    }
    """
}

private extension MarkupRewriter {
    /// `defaultVisit` for the `Sanitiser` and the `PreviewContentFilter`:
    /// a node type not in `MarkdownHTML.passesThrough` never reaches the
    /// formatter. One that wraps other nodes is replaced by what it wraps,
    /// so `^[text](attributes)` keeps its text, formatting and all; an inline
    /// leaf by its plain text, which the formatter escapes; a block leaf by
    /// nothing.
    ///
    /// The replacing has to happen a level up, where a parent rebuilds its
    /// children, because a rewriter maps one node to one node.
    mutating func failClosedVisit(_ markup: Markup) -> Markup? {
        guard MarkdownHTML.passesThrough(markup) else {
            // Reached only for an unknown node visited directly, not as a child.
            return (markup as? InlineMarkup).map { Text($0.plainText) }
        }
        return markup.rebuilt(with: failClosedChildren(of: markup))
    }

    private mutating func failClosedChildren(of markup: Markup) -> [Markup] {
        var children: [Markup] = []
        for child in markup.children {
            if MarkdownHTML.passesThrough(child) {
                if let rewritten = visit(child) { children.append(rewritten) }
            } else if child.childCount > 0 {
                children.append(contentsOf: failClosedChildren(of: child))
            } else if let inline = child as? InlineMarkup, !inline.plainText.isEmpty {
                children.append(Text(inline.plainText))
            }
        }
        return children
    }
}
