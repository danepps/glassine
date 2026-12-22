import Foundation
import GlassineMarkdown

// PROVISIONAL C interface for a future C# caller. Version 1 uses two borrowed
// UTF-8 buffers, each followed by an intptr_t byte count excluding any terminator.
// Each count must fit a signed 32-bit integer. Supply readable buffers of
// the indicated lengths, including a non-null pointer for empty Markdown. Free each
// returned NUL-terminated UTF-8 JSON string exactly once with glassine_markdown_free.
//
// All option keys are optional. Use {} for reader defaults. Supply either a
// built-in styleID or trusted css (inserted verbatim). baseDirectory is a local
// directory path. Omit it to disable local image reads. Preview selects the
// renderer's passive HTML and fragment links, without the Quick Look sidebar.
// Results contain html, headings [{level, text, ordinal}] (zero-based), and
// stats {words}. Failures contain only an error string.
private struct Options: Decodable {
    enum Layout: String, Decodable { case pages, continuous }
    enum Output: String, Decodable { case reader, preview }

    let styleID: String?
    let css: String?
    let bodySize: Int?
    let layout: Layout?
    let baseDirectory: String?
    let output: Output?
    let title: String?
}

private struct ResultPage: Encodable {
    struct Heading: Encodable {
        let level: Int
        let text: String
        let ordinal: Int
    }

    let html: String
    let headings: [Heading]
    let stats: [String: Int]
}

@_cdecl("glassine_markdown_version")
public func glassine_markdown_version() -> Int32 { 1 }

@_cdecl("glassine_markdown_free")
public func glassine_markdown_free(_ string: UnsafeMutablePointer<CChar>?) {
    string?.deallocate()
}

@_cdecl("glassine_markdown_render")
public func glassine_markdown_render(
    _ markdown: UnsafePointer<UInt8>?, _ markdownLength: Int,
    _ optionsJSON: UnsafePointer<UInt8>?, _ optionsLength: Int
) -> UnsafeMutablePointer<CChar> {
    guard let markdown, let optionsJSON,
          (0...Int(Int32.max)).contains(markdownLength),
          (1...Int(Int32.max)).contains(optionsLength) else {
        return json(["error": "Missing buffer or invalid byte count."])
    }
    let bytes = UnsafeBufferPointer(start: markdown, count: markdownLength)
    guard let source = String(bytes: bytes, encoding: .utf8) else {
        return json(["error": "Markdown must be valid UTF-8."])
    }
    // JSONDecoder also accepts UTF-16 and UTF-32. Require UTF-8 on the wire.
    let data = Data(bytes: optionsJSON, count: optionsLength)
    guard !data.contains(0), String(data: data, encoding: .utf8) != nil,
          let options = try? JSONDecoder().decode(Options.self, from: data) else {
        return json(["error": "Invalid UTF-8 JSON options."])
    }

    let preview = options.output == .preview
    let id = options.styleID ?? MarkdownStyle.defaultID
    guard options.css == nil || options.styleID == nil,
          MarkdownStyle.builtIns.contains(where: { $0.id == id }) else {
        return json(["error": "Use a built-in styleID or supply css alone."])
    }
    let size = options.bodySize ?? (preview ? 12 : 11)
    guard size > 0 else { return json(["error": "bodySize must be positive."]) }
    let layout = options.layout ?? (preview ? .continuous : .pages)
    let styling = MarkdownStyling(styleID: id, css: options.css ?? MarkdownHTML.builtInStyle(id),
                                  size: size, layout: layout == .pages ? .pages : .continuous)
    var directory: URL?
    if let path = options.baseDirectory {
        guard !path.isEmpty, !path.contains("\0") else {
            return json(["error": "Invalid baseDirectory path."])
        }
        directory = URL(fileURLWithPath: path, isDirectory: true)
    }

    let body = MarkdownHTML.body(fromMarkdown: source, baseDirectory: directory,
                                 output: preview ? .preview : .pdf)
    let page = MarkdownHTML.page(body: body.html, title: options.title ?? "", styling: styling)
    let headings = body.headings.map {
        ResultPage.Heading(level: $0.level, text: $0.title, ordinal: $0.index)
    }
    return json(ResultPage(html: page, headings: headings, stats: ["words": body.stats.words]))
}

private func json<T: Encodable>(_ value: T) -> UnsafeMutablePointer<CChar> {
    let data = (try? JSONEncoder().encode(value)) ?? Data(#"{"error":"JSON encoding failed."}"#.utf8)
    let string = UnsafeMutablePointer<CChar>.allocate(capacity: data.count + 1)
    data.copyBytes(to: UnsafeMutableRawBufferPointer(start: string, count: data.count))
    string[data.count] = 0
    return string
}
