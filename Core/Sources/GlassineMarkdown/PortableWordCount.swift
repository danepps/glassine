/// The word count used where Foundation has no `.byWords` enumeration
/// (swift-corelibs-foundation, so Windows and Linux). Apple platforms keep
/// `enumerateSubstrings(options: [.byWords, .localized])`; this is compiled
/// there too only so that the tests can run it and compare the two.
enum PortableWordCount {
    /// Runs of Unicode letters and numbers, keeping contractions together.
    static func count(_ text: String) -> Int {
        var words = 0
        var inWord = false
        for character in text {
            if character.isLetter || character.isNumber {
                if !inWord { words += 1 }
                inWord = true
            } else if character != "'" && character != "\u{2019}" {
                inWord = false
            }
        }
        return words
    }
}
