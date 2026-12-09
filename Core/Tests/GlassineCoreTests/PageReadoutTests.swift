import Testing
@testable import GlassineCore

@Suite("PageReadout")
struct PageReadoutTests {

    @Test("A label of its own leads; the physical place follows in brackets")
    func labelled() {
        let text = PageReadout.text(index: 1, pageCount: 20, label: "ii")
        #expect(text == PageReadout.Text(prefix: "", value: "ii", trailing: " (2 of 20)",
                                         isLabelled: true))
        #expect(text.string == "ii (2 of 20)")
        #expect(PageReadout.text(index: 2, pageCount: 4, label: " A-1 ").string == "A-1 (3 of 4)")
        // A numeric label offset from the physical page is still a label.
        #expect(PageReadout.text(index: 4, pageCount: 6, label: "1").string == "1 (5 of 6)")
    }

    @Test("No label, a blank one, or the page's own number keeps the plain readout")
    func plain() {
        let expected = PageReadout.Text(prefix: "Page ", value: "2", trailing: " of 20",
                                        isLabelled: false)
        #expect(PageReadout.text(index: 1, pageCount: 20, label: nil) == expected)
        #expect(PageReadout.text(index: 1, pageCount: 20, label: "") == expected)
        #expect(PageReadout.text(index: 1, pageCount: 20, label: "  ") == expected)
        #expect(PageReadout.text(index: 1, pageCount: 20, label: "2") == expected)
        #expect(PageReadout.text(index: 1, pageCount: 20, label: " 2 ") == expected)
        #expect(expected.string == "Page 2 of 20")
    }

    @Test("Sizing samples: unchanged without labels, an allowance with them")
    func sizing() {
        #expect(PageReadout.sizingSamples(pageCount: 312, labelled: false) == ["Page 312 of 312"])
        #expect(PageReadout.sizingSamples(pageCount: 0, labelled: false) == ["Page 1 of 1"])
        #expect(PageReadout.sizingSamples(pageCount: 312, labelled: true)
                == ["Page 312 of 312", "XXVIII (312 of 312)"])
    }

    /// One unit per character, so the arithmetic is visible.
    private func count(_ text: String) -> Double { Double(text.count) }

    @Test("A label that fits is left alone")
    func fits() {
        #expect(PageReadout.fitted("A-12", within: 4, measure: count) == "A-12")
        #expect(PageReadout.fitted("", within: 0, measure: count) == "")
    }

    @Test("A long label gives way in the middle, keeping both ends")
    func shortened() {
        let label = "Appendix Table S-12"   // 19 characters
        let fitted = PageReadout.fitted(label, within: 9, measure: count)
        #expect(fitted == "Appe\u{2026}S-12")
        #expect(fitted.count == 9)
        #expect(PageReadout.fitted(label, within: 18, measure: count).count == 18)
        #expect(PageReadout.fitted(label, within: 2, measure: count) == "A\u{2026}")
        // No room at all: the ellipsis alone, never an overflowing label.
        #expect(PageReadout.fitted(label, within: 0, measure: count) == "\u{2026}")
    }

    @Test("Shortening is measured, so wide characters cost more")
    func measured() {
        let wide: (String) -> Double = { text in
            text.reduce(0) { $0 + ($1 == "W" ? 3 : 1) }
        }
        let fitted = PageReadout.fitted("WWWWiiii", within: 7, measure: wide)
        #expect(wide(fitted) <= 7)
        #expect(fitted == "W\u{2026}i")
        // Counting characters instead would have kept six and overflowed.
        #expect(PageReadout.fitted("WWWWiiii", within: 7, measure: count) == "WWW\u{2026}iii")
    }

    @Test("The field opens with the label when typing it back lands on this page")
    func prefillLabel() {
        let labels = ["i", "ii", "A-1", "A-2"]
        let jump = PageJump(labels: labels)
        for index in labels.indices {
            let prefill = PageReadout.prefill(index: index, label: labels[index], jump: jump)
            #expect(prefill == labels[index])
            #expect(jump.resolve(prefill) == index)
        }
    }

    @Test("A repeated label opens the later page with its number instead")
    func prefillDuplicate() {
        let labels = ["A-1", "A-2", "A-1", "A-2"]
        let jump = PageJump(labels: labels)
        #expect(PageReadout.prefill(index: 0, label: "A-1", jump: jump) == "A-1")
        #expect(PageReadout.prefill(index: 2, label: "A-1", jump: jump) == "3")
        #expect(PageReadout.prefill(index: 3, label: "A-2", jump: jump) == "4")
        #expect(jump.resolve("3") == 2 && jump.resolve("4") == 3)
    }

    @Test("A whole-number label opens with the label, which leads back to it")
    func prefillNumeric() {
        // Front matter, then the body numbered from 1 again.
        let labels = ["i", "ii", "1", "2", "3"]
        let jump = PageJump(labels: labels)
        #expect(PageReadout.prefill(index: 2, label: "1", jump: jump) == "1")
        #expect(PageReadout.prefill(index: 4, label: "3", jump: jump) == "3")
        #expect(jump.resolve("1") == 2 && jump.resolve("3") == 4)
        #expect(PageReadout.prefill(index: 1, label: "ii", jump: jump) == "ii")
        let late = PageJump(labels: ["10", "11", "12"])
        #expect(PageReadout.prefill(index: 1, label: "11", jump: late) == "11")
        #expect(late.resolve("11") == 1)
    }

    @Test("Two parts numbered from 1: the second part's pages open with their number")
    func prefillRestartedNumbering() {
        let labels = ["1", "2", "1", "2"]
        let jump = PageJump(labels: labels)
        #expect(PageReadout.prefill(index: 2, label: "1", jump: jump) == "3")
        #expect(jump.resolve("3") == 2)
        // The number can itself be an earlier page's label; the field treats
        // an unchanged prefill as staying put, so this cannot jump.
        let clash = PageJump(labels: ["3", "A", "A"])
        #expect(PageReadout.prefill(index: 2, label: "A", jump: clash) == "3")
        #expect(clash.resolve("3") == 0)
    }

    @Test("No label worth showing: the number, as before")
    func prefillPlain() {
        let jump = PageJump(labels: [nil, "2", ""])
        #expect(PageReadout.prefill(index: 0, label: nil, jump: jump) == "1")
        #expect(PageReadout.prefill(index: 1, label: "2", jump: jump) == "2")
        #expect(PageReadout.prefill(index: 2, label: "", jump: jump) == "3")
    }

    @Test("Ranges that only restate the page numbers need no label read")
    func restatingRanges() {
        typealias Range = PageReadout.LabelRange
        #expect(PageReadout.onlyRestatesPageNumbers([]))
        #expect(PageReadout.onlyRestatesPageNumbers([Range(start: 0, style: "D")]))
        #expect(PageReadout.onlyRestatesPageNumbers([
            Range(start: 0, style: "D"), Range(start: 10, style: "D", firstNumber: 11)
        ]))
        // No style and no prefix labels every page with nothing.
        #expect(PageReadout.onlyRestatesPageNumbers([Range(start: 0, style: nil)]))

        #expect(!PageReadout.onlyRestatesPageNumbers([Range(start: 0, style: "r")]))
        #expect(!PageReadout.onlyRestatesPageNumbers([
            Range(start: 0, style: "r"), Range(start: 4, style: "D")
        ]))
        #expect(!PageReadout.onlyRestatesPageNumbers([Range(start: 0, style: "D", prefix: "A-")]))
        #expect(!PageReadout.onlyRestatesPageNumbers([Range(start: 0, style: nil, prefix: "Cover")]))
        #expect(!PageReadout.onlyRestatesPageNumbers([Range(start: 0, style: "D", firstNumber: 5)]))
    }
}
