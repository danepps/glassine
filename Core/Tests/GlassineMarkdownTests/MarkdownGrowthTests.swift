import Foundation
import Testing

@testable import GlassineMarkdown

/// Conversion time must grow with the document, not with its square.
///
/// Each shape is converted at one size and at four times that size. Linear
/// work takes about 4 times as long and quadratic work about 16, so the bound
/// is 10. A ratio of two times taken moments apart on the same machine does
/// not depend on how fast the machine is, and the smallest of several runs
/// drops the ones another process interrupted. A shape fails only if every
/// attempt is over the bound, so one bad stretch on a shared runner is not
/// enough; quadratic code is over it every time.
@Suite("Markdown conversion time grows linearly", .serialized)
struct MarkdownGrowthTests {
    struct Shape: CustomTestStringConvertible, Sendable {
        let name: String
        let size: Int
        let document: @Sendable (Int) -> String
        var testDescription: String { name }
    }

    static let shapes = [
        Shape(name: "many paragraphs", size: 150) { count in
            (0..<count).map { "Paragraph \($0), a few words." }.joined(separator: "\n\n")
        },
        Shape(name: "one paragraph of many inline elements", size: 40) { count in
            (0..<count).map { "*a\($0)* `b` [c](https://example.com/\($0))" }.joined(separator: " and ")
        },
        Shape(name: "one paragraph of many bare addresses", size: 100) { count in
            (0..<count).map { "see https://example.com/\($0)" }.joined(separator: " ")
        },
        Shape(name: "one paragraph of many images", size: 120) { count in
            (0..<count).map { "![a](https://example.com/\($0).png)" }.joined(separator: " ")
        },
        Shape(name: "many footnotes", size: 150) { count in
            (0..<count).map { "Claim \($0).[^n\($0)]\n\n[^n\($0)]: Note \($0)." }.joined(separator: "\n\n")
        },
        // One note, so that the references are the work and not the notes.
        Shape(name: "many references to one footnote", size: 200) { count in
            (0..<count).map { "Claim \($0).[^n]" }.joined(separator: "\n\n") + "\n\n[^n]: Note."
        },
        Shape(name: "a long table", size: 120) { count in
            "| A | B |\n| --- | --- |\n"
                + (0..<count).map { "| \($0) | *b* |" }.joined(separator: "\n")
        },
        Shape(name: "many headings", size: 120) { count in
            (0..<count).map { "## Section \($0)\n\nText." }.joined(separator: "\n\n")
        }
    ]

    @Test("Four times the document takes less than ten times as long", arguments: shapes)
    func fourTimesTheSize(shape: Shape) {
        // The image pass runs only with a folder; nothing here reads from it.
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        for output in [MarkdownHTML.Output.pdf, .preview] {
            var ratios: [Double] = []
            for _ in 0..<3 {
                let small = Self.shortestTime(shape.document(shape.size), folder, output, runs: 3)
                let large = Self.shortestTime(shape.document(shape.size * 4), folder, output, runs: 2)
                ratios.append(large / small)
                if large < small * 10 { break }
            }
            #expect(ratios.contains { $0 < 10 }, "\(shape.name), \(output): \(ratios)")
        }
    }

    private static func shortestTime(_ markdown: String, _ folder: URL,
                                     _ output: MarkdownHTML.Output, runs: Int) -> Double {
        (0..<runs).map { _ in
            let start = processorTime()
            _ = MarkdownHTML.body(fromMarkdown: markdown, baseDirectory: folder, output: output)
            return processorTime() - start
        }.min() ?? 0
    }

    /// Nanoseconds. On Apple platforms this thread's own processor time, which
    /// other tests and processes do not add to; elsewhere the elapsed time.
    private static func processorTime() -> Double {
        #if canImport(Darwin)
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID))
        #else
        return Double(DispatchTime.now().uptimeNanoseconds)
        #endif
    }
}
