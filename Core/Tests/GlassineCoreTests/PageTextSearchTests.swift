import Foundation
import PDFKit
import Testing
@testable import GlassineCore

@Suite("Searching a page's text")
struct PageTextSearchTests {
    private func found(_ query: String, in text: String,
                       options: NSString.CompareOptions = FindController.searchOptions) -> [String] {
        PageTextSearch(text).ranges(of: query, options: options)
            .map { "\($0.location) " + (text as NSString).substring(with: $0) }
    }

    @Test("A match that begins or ends inside a ligature takes the whole of it",
          arguments: [
            ("ficial", "o\u{FB03}cial", ["1 \u{FB03}cial"]),
            ("of", "o\u{FB03}cial", ["0 o\u{FB03}"]),
            ("ffi", "o\u{FB03}cial", ["1 \u{FB03}"]),
            ("i", "o\u{FB03}cial", ["1 \u{FB03}", "3 i"]),
            ("DIFF", "di\u{FB00}er", ["0 di\u{FB00}"]),
            ("lat", "\u{FB02}at", ["0 \u{FB02}at"]),
            ("in", "\u{FB01}n", ["0 \u{FB01}n"]),
            ("fle", "wa\u{FB04}e", ["2 \u{FB04}e"]),
            ("tart", "\u{FB06}art \u{FB05}art", ["0 \u{FB06}art", "5 \u{FB05}art"]),
            // Begins in one ligature and ends in the next.
            ("ff", "\u{FB01}\u{FB02} o\u{FB00}", ["4 \u{FB00}"]),
            ("if", "\u{FB01}\u{FB02}", ["0 \u{FB01}\u{FB02}"]),
          ])
    func ligatures(query: String, text: String, expected: [String]) {
        #expect(found(query, in: text) == expected)
    }

    @Test("Two hits inside one ligature are one place on the page")
    func oncePerLigature() {
        #expect(found("f", in: "o\u{FB03}ce of") == ["1 \u{FB03}", "6 f"])
        #expect(found("f", in: "\u{FB00}\u{FB00}") == ["0 \u{FB00}", "1 \u{FB00}"])
        // Sharing a ligature is not being the same place.
        #expect(found("fof", in: "fo\u{FB00}of") == ["0 fo\u{FB00}", "2 \u{FB00}of"])
    }

    @Test("Positions count UTF-16 units, whatever comes before the match")
    func positions() {
        let text = "\u{1D400} \u{1F600} e\u{301}te\u{301} Stra\u{DF}e o\u{FB03}ce \u{1F600}\u{FB01}n"
        // Foundation's match stops short of an accent stored after its letter.
        #expect(found("ete", in: text) == ["6 e\u{301}te"])
        #expect(found("STRASSE", in: text) == ["12 Stra\u{DF}e"])
        #expect(found("fice", in: text) == ["20 \u{FB03}ce"])
        #expect(found("\u{1F600}f", in: text) == ["24 \u{1F600}\u{FB01}"])
        #expect(found("in", in: text) == ["26 \u{FB01}n"])
    }

    @Test("A ligature in the query stands for its letters")
    func ligatureInQuery() {
        #expect(found("o\u{FB03}ce", in: "office o\u{FB03}ce") == ["0 office", "7 o\u{FB03}ce"])
        // Foundation takes U+FB01 for an f with an accented letter as well.
        #expect(found("\u{FB01}", in: "caf\u{E9} fig") == ["5 fi"])
    }

    @Test("Without the options, case and accents count")
    func plainOptions() {
        #expect(found("fice", in: "O\u{FB03}ce OFFICE", options: []) == ["1 \u{FB03}ce"])
        #expect(found("cafe", in: "caf\u{E9}", options: []).isEmpty)
    }

    @Test("Matches do not overlap, and nothing is found in or for nothing")
    func edges() {
        #expect(found("aa", in: "aaaaa") == ["0 aa", "2 aa"])
        #expect(found("a", in: "").isEmpty)
        #expect(found("", in: "a").isEmpty)
        #expect(found("\u{301}", in: "a").isEmpty)
        // Foundation finds this accent, with a length of nothing, for ever.
        #expect(found("\u{93C}", in: "\u{921}\u{93C} x").isEmpty)
        #expect(found("o\u{FB03}cial", in: "o\u{FB03}").isEmpty)
    }

    /// Foundation gives another answer when the same text is stored as UTF-8.
    @Test("How the text is stored makes no difference")
    func storage() {
        let text = "\u{92A}\u{947}\u{92F}\u{930} \u{915}\u{940} \u{967} 1"
        let units = Array(text.utf16)
        let stored = NSString(characters: units, length: units.count) as String
        var native = String(decoding: Array(text.utf8), as: UTF8.self)
        native.makeContiguousUTF8()
        for query in ["\u{940}", "\u{947}\u{92F}", "\u{915}", "1"] {
            #expect(PageTextSearch(native).ranges(of: query, options: FindController.searchOptions)
                == PageTextSearch(stored).ranges(of: query, options: FindController.searchOptions))
        }
    }

    /// Every way the search could differ from the one PDFKit runs, on text
    /// without ligatures: the results have to be the same, one for one.
    @Test("Without ligatures the matches are PDFKit's own")
    func sameAsPDFKit() throws {
        let document = makeTextPDF(pages: [
            "The quick brown\nfox  jumps over the consti-\ntution, self-made and soft\u{AD}hyphened",
            "Stra\u{DF}e STRASSE caf\u{E9} cafe\u{301} CAF\u{C9} na\u{EF}ve \u{E6}ther don\u{2019}t don't aaaa",
            "\u{1D400} after \u{1F600} word \u{5E9}\u{5DC}\u{5D5}\u{5DD} end nb\u{A0}space x\u{B2} \u{BD}",
        ])
        try #require(document.page(at: 2)).rotation = 90
        func describe(_ selection: PDFSelection) -> String {
            let page = selection.pages[0]
            return "\(document.index(for: page)) \(selection.range(at: 0, on: page)) \(selection.bounds(for: page))"
        }
        let queries = ["the", "brown fox", "brown\nfox", "fox jumps", "fox  jumps", "constitution", "tution",
                       "self-made", "selfmade", "softhyphen", "soft", "strasse", "\u{DF}", "ss", "cafe", "caf\u{E9}",
                       "naive", "\u{E6}", "ae", "don't", "don\u{2019}t", "aa", "after", "word", "\u{1F600} word",
                       "\u{5E9}\u{5DC}\u{5D5}\u{5DD}", "end", "nb space", "x2", "e", " ", "end the", "zzz"]
        var hits = 0
        for query in queries {
            for options in [FindController.searchOptions, []] {
                let expected = document.findString(query, withOptions: options).map(describe)
                let ours = (0..<document.pageCount).flatMap { index in
                    document.page(at: index)!.selections(matching: query, options: options).map(describe)
                }
                #expect(ours == expected, "\(query)")
                hits += ours.count
            }
        }
        #expect(hits > 100)
    }
}
