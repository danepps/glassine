import Foundation
import PDFKit

/// The text of one page made ready to search, with a way back from a match to
/// the characters PDFKit counts.
///
/// PDFKit's own search is Foundation's: it runs `range(of:options:)` over each
/// page's text in turn and turns every range into a selection. That matches a
/// ligature character such as U+FB03 only whole, so "official" is found and
/// "ficial" is not. Here the same Foundation search runs over the text with the
/// ligatures taken apart, and a match that begins or ends inside one is widened
/// to the whole character, which is the least a selection can hold. A page
/// without ligatures is searched exactly as PDFKit searches it.
///
/// All offsets are UTF-16, as `NSString`, `NSRange` and `PDFPage` count them.
struct PageTextSearch {
    /// What is searched. It has to be a string that stores UTF-16, as the ones
    /// PDFKit searches do: Foundation gives other answers for a string stored
    /// as UTF-8, which is what a Swift `String` becomes once it is changed.
    /// (Measured on macOS 27.2 with Hindi text: a query for a vowel sign has
    /// 1,651 matches in one storage and none in the other.)
    private let text: NSString
    /// For each unit of `text`, the unit of the page's text it came from. Nil
    /// when there was no ligature and the two are the same.
    private let origins: [Int]?

    init(_ pageText: String) {
        let page = pageText as NSString
        var units = [unichar](repeating: 0, count: page.length)
        page.getCharacters(&units, range: NSRange(location: 0, length: page.length))
        guard units.contains(where: { JoinedLetters.letters($0) != nil }) else {
            text = NSString(characters: units, length: units.count)
            origins = nil
            return
        }
        var apart: [unichar] = []
        var origins: [Int] = []
        apart.reserveCapacity(units.count + 64)
        origins.reserveCapacity(units.count + 64)
        for (index, unit) in units.enumerated() {
            if let letters = JoinedLetters.letters(unit) {
                for letter in letters.utf16 {
                    apart.append(letter)
                    origins.append(index)
                }
            } else {
                apart.append(unit)
                origins.append(index)
            }
        }
        text = NSString(characters: apart, length: apart.count)
        self.origins = origins
    }

    /// Where `query` occurs, in order, as ranges of the page's own text. As in
    /// PDFKit's search, the matches do not overlap in the text searched: "aa"
    /// is in "aaaa" twice. Two that fall inside the same ligature ("f" in the
    /// one character for "ffi") are one place on the page and are given once.
    func ranges(of query: String, options: NSString.CompareOptions) -> [NSRange] {
        let query = JoinedLetters.apart(query)
        guard !query.isEmpty else { return [] }
        var found: [NSRange] = []
        var start = 0
        while start < text.length {
            let match = text.range(of: query, options: options,
                                   range: NSRange(location: start, length: text.length - start))
            // A lone combining mark can be found with no length. PDFKit's search
            // never gets past that; this one gives up on the page.
            guard match.location != NSNotFound, match.length > 0 else { break }
            start = NSMaxRange(match)
            let range = original(match)
            if found.last != range { found.append(range) }
        }
        return found
    }

    private func original(_ range: NSRange) -> NSRange {
        guard let origins else { return range }
        let first = origins[range.location]
        let last = origins[NSMaxRange(range) - 1]
        return NSRange(location: first, length: last - first + 1)
    }
}

extension PDFPage {
    /// Every place on this page where `query` occurs, in the order of the
    /// page's text.
    func selections(matching query: String, options: NSString.CompareOptions) -> [PDFSelection] {
        guard let string else { return [] }
        return PageTextSearch(string).ranges(of: query, options: options)
            .compactMap { selection(for: $0) }
    }
}
