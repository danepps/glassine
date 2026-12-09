import Foundation

/// What the toolbar's page indicator says, and what Go to Page opens with.
///
/// A page whose label says something its physical number does not (front
/// matter "ii", an appendix's "A-1") reads "ii (2 of 20)": the label first,
/// the way a citation names the page, and its place in the file after it.
/// Every other page keeps "Page 2 of 20". The platform reads the current
/// page's label and measures text; this only decides.
public enum PageReadout {

    /// The readout in its three runs: `value` is drawn in the label colour,
    /// `prefix` and `trailing` a shade back.
    public struct Text: Equatable, Sendable {
        public let prefix: String
        public let value: String
        public let trailing: String
        /// True when `value` is the page's label rather than its number.
        public let isLabelled: Bool

        public var string: String { prefix + value + trailing }
    }

    /// `label` as the indicator would show it, or nil when it says nothing the
    /// physical number does not: missing, blank, or the number itself.
    public static func distinctLabel(_ label: String?, index: Int) -> String? {
        guard let label else { return nil }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != String(index + 1) else { return nil }
        return trimmed
    }

    /// The readout for the zero-based page `index`. `label` is nil for a
    /// document whose catalog has no labels worth reading.
    public static func text(index: Int, pageCount: Int, label: String?) -> Text {
        let number = index + 1
        guard let label = distinctLabel(label, index: index) else {
            return Text(prefix: "Page ", value: "\(number)", trailing: " of \(pageCount)",
                        isLabelled: false)
        }
        return Text(prefix: "", value: label, trailing: " (\(number) of \(pageCount))",
                    isLabelled: true)
    }

    /// The room a label gets when the capsule is sized, so the capsule can be
    /// fixed at open without reading every page's label. Roman front matter
    /// to xxviii and appendix pages like "A-123" fit; anything longer is
    /// shortened in the middle by `fitted`.
    public static let labelAllowance = "XXVIII"

    /// The strings the capsule must hold for a document of `pageCount` pages,
    /// widest page numbers assumed. Without labels that is exactly the
    /// unlabelled readout, so such a document keeps the width it always had.
    public static func sizingSamples(pageCount: Int, labelled: Bool) -> [String] {
        let count = max(pageCount, 1)
        let plain = text(index: count - 1, pageCount: count, label: nil).string
        guard labelled else { return [plain] }
        return [plain, labelAllowance + " (\(count) of \(count))"]
    }

    /// `label` shortened in the middle ("Appen…A-12") to the most characters
    /// that `measure` says fit within `width`; whole when it already fits.
    /// Both ends survive because either can be the part that tells pages
    /// apart. Measured, not counted: the indicator's font is proportional.
    public static func fitted(_ label: String, within width: Double,
                              measure: (String) -> Double) -> String {
        guard measure(label) > width else { return label }
        let characters = Array(label)
        func shortened(keeping keep: Int) -> String {
            let head = (keep + 1) / 2
            return String(characters.prefix(head)) + "\u{2026}"
                + String(characters.suffix(keep - head))
        }
        // Wider the more is kept, so the most that fits is a binary search.
        var low = 0, high = characters.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if measure(shortened(keeping: mid)) <= width { low = mid } else { high = mid - 1 }
        }
        return shortened(keeping: low)
    }

    /// What Go to Page opens with on the zero-based page `index`: the label
    /// the indicator shows, if typing it back unchanged lands on this same
    /// page, and the physical number otherwise. A label fails that when an
    /// earlier page carries it too. The number can itself be some other
    /// page's label, so committing the prefill unchanged should stay put
    /// rather than resolve it again.
    public static func prefill(index: Int, label: String?, jump: PageJump) -> String {
        if let label = distinctLabel(label, index: index), jump.resolve(label) == index {
            return label
        }
        return String(index + 1)
    }

    // MARK: The catalog's numbering

    /// One range of a /PageLabels number tree as the catalog states it: the
    /// page it starts on, its numbering style (/S, nil when it has none),
    /// prefix (/P) and first number (/St).
    public struct LabelRange: Equatable, Sendable {
        public let start: Int
        public let style: String?
        public let prefix: String
        public let firstNumber: Int

        public init(start: Int, style: String?, prefix: String = "", firstNumber: Int = 1) {
            self.start = start
            self.style = style
            self.prefix = prefix
            self.firstNumber = firstNumber
        }

        /// True when every page in the range is labelled with its own physical
        /// number, or with nothing: decimal, unprefixed, counting from the
        /// range's own position. Many generated PDFs carry only such ranges.
        public var restatesPageNumbers: Bool {
            guard prefix.isEmpty else { return false }
            guard let style else { return true }
            return style == "D" && firstNumber == start + 1
        }
    }

    /// True when no range can produce a label worth showing, so neither the
    /// indicator nor Go to Page need ask a single page for its label.
    public static func onlyRestatesPageNumbers(_ ranges: [LabelRange]) -> Bool {
        ranges.allSatisfy(\.restatesPageNumbers)
    }
}
