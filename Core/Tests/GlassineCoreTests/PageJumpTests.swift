import Testing
@testable import GlassineCore

@Suite("PageJump")
struct PageJumpTests {

    /// Front matter, then an appendix: the shape that prompted the feature.
    private let fourPages = PageJump(labels: ["i", "ii", "A-1", "A-2"])

    @Test("A label finds its page, exactly or by case")
    func labels() {
        #expect(fourPages.resolve("A-1") == 2)
        #expect(fourPages.resolve("a-2") == 3)
        #expect(fourPages.resolve("ii") == 1)
        #expect(fourPages.resolve("II") == 1)
        #expect(fourPages.resolve("i") == 0)
    }

    @Test("Spaces and dashes are forgiven, the dashes last")
    func normalised() {
        #expect(fourPages.resolve("A1") == 2)
        #expect(fourPages.resolve("a1") == 2)
        #expect(fourPages.resolve(" A - 2 ") == 3)
        #expect(fourPages.resolve("A\u{2013}1") == 2)   // en dash
        #expect(fourPages.resolve("A\u{2014}1") == 2)   // em dash
        #expect(fourPages.resolve("A\u{2212}2") == 3)   // minus sign
        // The other way round: a typeset label, a typed hyphen.
        let typeset = PageJump(labels: ["i", "B\u{2013}7"])
        #expect(typeset.resolve("b-7") == 1)
        #expect(typeset.resolve("B7") == 1)
    }

    @Test("A whole number in range that is no label is the physical page; out of range, nothing")
    func physical() {
        #expect(fourPages.resolve("3") == 2)
        #expect(fourPages.resolve(" 1 ") == 0)
        #expect(fourPages.resolve("9") == nil)
        #expect(fourPages.resolve("0") == nil)
        #expect(fourPages.resolve("-1") == nil)
    }

    @Test("A whole number that is a label goes to the labelled page")
    func numericLabels() {
        let jump = PageJump(labels: ["i", "ii", "1", "2", "3"])
        #expect(jump.resolve("1") == 2)
        #expect(jump.resolve("2") == 3)
        #expect(jump.resolve("3") == 4)
        // No page is labelled 4 or 5: those are still physical pages.
        #expect(jump.resolve("4") == 3)
        #expect(jump.resolve("5") == 4)
        #expect(jump.resolve("ii") == 1)
    }

    @Test("A repeated numeric label means its first page, even where it is that page's own number")
    func restartedNumbering() {
        let jump = PageJump(labels: ["1", "2", "1", "2", "x"])
        #expect(jump.resolve("1") == 0)
        #expect(jump.resolve("2") == 1)
        #expect(jump.resolve("3") == 2)
        #expect(jump.resolve("5") == 4)
        #expect(jump.hasLabels)
    }

    @Test("Only an exact label beats a physical page; a looser match does not")
    func looseMatchesYield() {
        let jump = PageJump(labels: ["5-", "A", "B", "C", "D", "E"])
        #expect(jump.resolve("5") == 4)
        #expect(jump.resolve("5-") == 0)
        // Past the last page a number can still find a loose match.
        let short = PageJump(labels: ["9-", "A"])
        #expect(short.resolve("9") == 0)
    }

    @Test("A number past the last page can still be a label")
    func numberBeyondTheEnd() {
        let jump = PageJump(labels: ["10", "11", "12"])
        #expect(jump.resolve("11") == 1)
        #expect(jump.resolve("2") == 1)
        #expect(jump.resolve("13") == nil)
        #expect(jump.resolve("12") == 2)
    }

    @Test("Duplicate labels: the first in the document wins, tier by tier")
    func duplicates() {
        let jump = PageJump(labels: ["i", "A-1", "x", "A-1"])
        #expect(jump.resolve("A-1") == 1)
        // An exact match later on beats a looser one earlier.
        let mixed = PageJump(labels: ["a-1", "A1", "A-1"])
        #expect(mixed.resolve("A-1") == 2)
        #expect(mixed.resolve("A1") == 1)
        #expect(mixed.resolve("a1") == 1)
    }

    @Test("Missing labels and labels that repeat the page number add nothing")
    func nilAndPlainLabels() {
        let jump = PageJump(labels: [nil, "2", nil, "A-1"])
        #expect(jump.hasLabels)
        #expect(jump.resolve("A-1") == 3)
        #expect(jump.resolve("2") == 1)
        #expect(!PageJump(labels: ["1", "2", nil]).hasLabels)
        #expect(!PageJump(labels: []).hasLabels)
        #expect(fourPages.hasLabels)
    }

    @Test("Empty, blank or unmatched input finds nothing")
    func nothing() {
        #expect(fourPages.resolve("") == nil)
        #expect(fourPages.resolve("   ") == nil)
        #expect(fourPages.resolve("-") == nil)
        #expect(fourPages.resolve("B-1") == nil)
        #expect(fourPages.resolve("iii") == nil)
        #expect(PageJump(labels: []).resolve("1") == nil)
        #expect(PageJump.resolve("A-2", labels: ["i", "ii", "A-1", "A-2"]) == 3)
    }
}
