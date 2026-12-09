import Foundation

/// What Go to Page makes of what the reader typed: a physical page number, or
/// one of the document's own page labels (front matter "ii", an appendix's
/// "A-1"), the way a citation names the page.
///
/// A label typed exactly wins, even over a whole number: the indicator reads
/// "1 (3 of 20)" on a body page labelled 1, so "1" goes there, to the first
/// page carrying that label. Only then does a whole number within the
/// document mean the physical page, so "5" in a book with no page labelled
/// 5 still goes to the fifth page; a near miss such as a label "5-" never
/// takes it. Anything else is looked up among the labels, strictest match
/// first, so a near miss never shadows an exact one further on.
///
/// Built once per document from its labels (index = physical page, zero-based)
/// and then reused; the platform reads the labels, this only decides.
public struct PageJump: Sendable {

    public let pageCount: Int
    private let entries: [Entry]

    /// One labelled page, with its label pre-folded for each looser tier so a
    /// lookup on a long document is string compares, not string building.
    private struct Entry: Sendable {
        let index: Int
        let exact: String
        let folded: String
        let dashed: String
        let dashless: String
    }

    /// Every labelled page is kept, even one whose label just repeats its
    /// physical number: "1" means the first page carrying the label 1, and
    /// in a book whose two parts are each numbered from 1 that is the first
    /// part's page, not the second's. A missing label is left out.
    public init(labels: [String?]) {
        pageCount = labels.count
        entries = labels.enumerated().compactMap { index, label in
            guard let label, !label.isEmpty else { return nil }
            let dashed = Self.dashed(label)
            return Entry(index: index, exact: label, folded: Self.folded(label),
                         dashed: dashed, dashless: Self.dashless(dashed))
        }
        hasLabels = entries.contains { $0.exact != String($0.index + 1) }
    }

    /// True when at least one page carries a label other than its own
    /// number, which is when the field is worth telling the reader that
    /// labels work.
    public let hasLabels: Bool

    /// The zero-based page `input` names, or nil when it names none. A whole
    /// number outside the document is nil unless some page is labelled with
    /// it; what to do with it then (Go to Page clamps) is the caller's call.
    public func resolve(_ input: String) -> Int? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let hit = entries.first(where: { $0.exact == text }) { return hit.index }
        if let number = Int(text), number >= 1, number <= pageCount {
            return number - 1
        }
        guard !entries.isEmpty else { return nil }
        let folded = Self.folded(text)
        if let hit = entries.first(where: { $0.folded == folded }) { return hit.index }
        let dashed = Self.dashed(text)
        if let hit = entries.first(where: { $0.dashed == dashed }) { return hit.index }
        let dashless = Self.dashless(dashed)
        guard !dashless.isEmpty else { return nil }
        return entries.first(where: { $0.dashless == dashless })?.index
    }

    /// Convenience for a one-off lookup.
    public static func resolve(_ input: String, labels: [String?]) -> Int? {
        PageJump(labels: labels).resolve(input)
    }

    // MARK: Normalising

    /// Case only. Locale-free, so "i" and "I" match on a Turkish system too.
    private static func folded(_ text: String) -> String {
        text.folding(options: .caseInsensitive, locale: nil)
    }

    /// Hyphens, the dashes a typesetter puts in "A–1", and the minus sign
    /// are typed interchangeably; they all become a plain hyphen.
    private static let dashes: Set<Character> = [
        "-", "\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{2014}", "\u{2212}"
    ]

    /// Folded, every space gone (a label "A - 1" or an input "A 1"), and every
    /// dash a plain hyphen.
    private static func dashed(_ text: String) -> String {
        String(folded(text).compactMap { character -> Character? in
            if character.isWhitespace { return nil }
            return dashes.contains(character) ? "-" : character
        })
    }

    /// The last resort: no dashes at all, so "a1" finds "A-1".
    private static func dashless(_ dashed: String) -> String {
        dashed.replacingOccurrences(of: "-", with: "")
    }
}
