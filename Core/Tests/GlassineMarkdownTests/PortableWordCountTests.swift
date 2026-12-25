import Foundation
import Testing
@testable import GlassineMarkdown

/// The portable counter runs on every platform here, so its numbers are
/// checked on the Mac too; on Apple platforms it is also compared with
/// `.byWords`, which the reader itself uses there.
@Suite("Portable word count")
struct PortableWordCountTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let name: String
        let text: String
        let words: Int
        var testDescription: String { name }
    }

    static let cases: [Case] = [
        Case(name: "ASCII", text: "The quick brown fox jumps over the lazy dog.", words: 9),
        Case(name: "accented Latin", text: "Café naïve résumé coöperate São Paulo Øresund", words: 7),
        Case(name: "decomposed accents", text: "Cafe\u{301} nai\u{308}ve", words: 2),
        Case(name: "German", text: "Straße Größenordnung", words: 2),
        Case(name: "Cyrillic", text: "Привет, мир", words: 2),
        Case(name: "Arabic", text: "مرحبا بالعالم", words: 2),
        Case(name: "Chinese", text: "我们今天去北京", words: 7),
        Case(name: "Japanese", text: "東京は日本の首都です", words: 9),
        Case(name: "Korean", text: "서울은 한국의 수도입니다", words: 3),
        Case(name: "Thai", text: "ภาษาไทยง่ายนิดเดียว", words: 1),
        Case(name: "emoji between words", text: "I 😀 love 👍🏽 Swift 🇺🇸 👨‍👩‍👧", words: 3),
        Case(name: "emoji alone", text: "😀 👍🏽 🇺🇸", words: 0),
        Case(name: "punctuation", text: "Hello, world! (Yes.) \"Quoted\" — dash… end?", words: 6),
        Case(name: "punctuation alone", text: "... --- !!! ¶ § †", words: 0),
        Case(name: "hyphens", text: "well-known state-of-the-art e-mail", words: 8),
        Case(name: "dashes between numbers", text: "pages 10–20 and 1990—2000", words: 6),
        Case(name: "straight apostrophes", text: "it's don't rock 'n' roll", words: 5),
        Case(name: "curly apostrophes", text: "it\u{2019}s don\u{2019}t \u{2018}quoted\u{2019} the dogs\u{2019} bowls", words: 6),
        Case(name: "apostrophe at a word's end", text: "James' book", words: 2),
        Case(name: "numbers", text: "3.14 1,000 2026-12-24 42 v1.2.3 $5 50%", words: 9),
        Case(name: "letters with numbers", text: "COVID-19 H2O 4th U.S.C. § 1983", words: 6),
        Case(name: "dotted and slashed", text: "example.com foo_bar a/b", words: 4),
        Case(name: "underscores", text: "snake_case_name", words: 1),
        Case(name: "underscores at the ends and alone", text: "foo_ _bar __ 1_2 ｆｕｌｌ＿ｗｉｄｔｈ", words: 5),
        Case(name: "colon and middle dot", text: "a:b l·l", words: 3),
        Case(name: "separators between letters and digits", text: "a.1 1.a a,b a'1 1'2 1;2 1,000,000", words: 11),
        Case(name: "two points in a row", text: "x..y 1..2 e.g. Mr.Smith", words: 6),
        Case(name: "soft hyphen, word joiner, zero width space",
             text: "co\u{AD}operate a\u{2060}b zero\u{200B}width", words: 4),
        Case(name: "Hebrew", text: "\u{05D0}\"\u{05D1} שָׁלוֹם", words: 2),
        Case(name: "Arabic-Indic digits", text: "١٢٣ ٤٥", words: 2),
        Case(name: "kana runs", text: "カタカナです", words: 2),
        Case(name: "hiragana run", text: "ひらがな", words: 1),
        Case(name: "spaces between kana", text: "ア イ カタカナ", words: 3),
        Case(name: "two ideographs", text: "漢字", words: 2),
        Case(name: "number signs that are not digits", text: "½ ¾ Ⅻ ① x² H₂O", words: 4),
        Case(name: "keycaps and symbols", text: "1️⃣ 2️⃣ C++ C# #tag @user", words: 6),
    ]

    /// Where the portable count and `.byWords` disagree, by case name. As
    /// measured on macOS 27: the scripts ICU segments with a dictionary
    /// (.byWords gives Chinese 4, Japanese 6, Thai 3, two ideographs 1), and
    /// spaces between kana, which .byWords counts as words (5).
    static let differsFromByWords: Set<String> = [
        "Chinese", "Japanese", "Thai", "two ideographs", "spaces between kana",
    ]

    @Test("Counts", arguments: cases)
    func counts(_ testCase: Case) {
        #expect(PortableWordCount.count(testCase.text) == testCase.words)
    }

    #if canImport(Darwin)
    @Test("Agrees with .byWords except where listed")
    func comparedWithByWords() {
        var differing: Set<String> = []
        for testCase in Self.cases {
            var byWords = 0
            let text = testCase.text
            text.enumerateSubstrings(in: text.startIndex..<text.endIndex,
                                     options: [.byWords, .localized]) { _, _, _, _ in byWords += 1 }
            if byWords != PortableWordCount.count(text) { differing.insert(testCase.name) }
        }
        #expect(differing == Self.differsFromByWords)
    }
    #endif
}
