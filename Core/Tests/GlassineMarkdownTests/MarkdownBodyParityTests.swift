import Foundation
import Testing

@testable import GlassineMarkdown

/// The Windows app shares this converter, so its body HTML must be the Mac's,
/// byte for byte. The digests were recorded on macOS. A mismatch on another
/// platform is a difference in the converter there, not a reason to re-record.
/// iOS is left out: its PDF output wraps headings differently on purpose.
#if !os(iOS)
@Suite("Markdown body parity across platforms")
struct MarkdownBodyParityTests {
    /// Joined with CRLF here, so the line endings do not depend on how the
    /// source file was checked out.
    private static let fixture = #"""
    ---
    title: Harbour survey
    tags: [tides, "quoted"]
    ---

    # Harbour survey

    A paragraph with *emphasis*, **strong text**, ~~struck text~~, `inline <code>`,
    "smart quotes", an en--dash, an em---dash and an ellipsis...  
    A hard break, then café, 潮汐表 and 🌊.

    ## Findings

    | Station | Depth (m) | Note |
    | :--- | ---: | :---: |
    | North | 12.5 | *calm* |
    | South \| East | 7 | see https://example.com/south?a=1&b=2 |

    - [x] Chart the channel
    - [ ] Mark the shoal
      1. Nested item
      2. Another, with [a link](https://example.org/a_(b) "A title")

    ## Findings

    ### See https://example.com/a--b for *more*[^depth]

    ```swift
    let depth = "12 < 13 && true"
    ```

    > A quotation with a [fragment link](#findings-1), a [relative link](notes/tide.md)
    > and a bare address: https://example.com/tides/~user, then text.[^depth]

    <div class="note" onclick="alert(1)">Raw <b>HTML</b> &amp; an entity</div>

    <script>alert("no")</script>

    <iframe src="https://example.com/frame"></iframe>

    Inline <meta http-equiv="refresh" content="0"> and <a href="glassine-outline://9">forged</a>.

    ![Dot](data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7)
    ![Remote](https://example.com/remote.png)

    [Script link](javascript:alert(1))

    ---

    [^depth]: Measured at *low* water, per https://example.com/datum.

        A second paragraph in the note.
    """#.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")

    @Test("The body of a representative document matches the digest recorded on macOS")
    func body() {
        for (output, expected) in [
            (MarkdownHTML.Output.pdf, "7626fa65fbbf453b32e8cc9e710f9b455857f0ca54b054c9e71815708cda2b51"),
            (.preview, "c66537c5218665fef9f51b565e9216ae40b8c0a71751082d83b0669d4c7e3a0a")
        ] {
            let html = MarkdownHTML.body(fromMarkdown: Self.fixture, baseDirectory: nil, output: output).html
            // On a mismatch the whole body goes into the log, to be compared
            // with the Mac's.
            #expect(PortableSHA256.hexDigest(of: html.utf8) == expected, "\(output): \(html)")
        }
    }
}
#endif
