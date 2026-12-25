/// The word count used where Foundation has no `.byWords` enumeration
/// (swift-corelibs-foundation, so Windows and Linux). Apple platforms keep
/// `enumerateSubstrings(options: [.byWords, .localized])`; this is compiled
/// there too only so that the tests can run it and compare the two.
///
/// It follows the default word boundaries of Unicode's UAX #29, which is what
/// `.byWords` does through ICU, so `3.14`, `1,000`, `U.S.C`, `example.com`,
/// `snake_case` and `it's` are one word each, as on the Mac. What it cannot
/// do is ICU's dictionary segmentation of scripts written without spaces:
/// each Chinese or Japanese ideograph counts as a word, a run of hiragana or
/// of katakana counts as one, and a Thai, Lao, Khmer or Burmese run between
/// spaces counts as one.
enum PortableWordCount {
    static func count(_ text: String) -> Int {
        // WB4: format characters (a soft hyphen, a word joiner) are skipped.
        let classes = text.compactMap(WordBreakClass.init)
        var words = 0
        var counted = false
        for index in classes.indices {
            if index == 0 || breaks(classes, before: index) { counted = false }
            if !counted && classes[index].isWordCharacter {
                words += 1
                counted = true
            }
        }
        return words
    }

    /// The UAX #29 rules that keep two characters in one word; every other
    /// pair is a boundary (WB999).
    private static func breaks(_ classes: [WordBreakClass], before index: Int) -> Bool {
        let left = classes[index - 1], right = classes[index]
        let next: WordBreakClass? = index + 1 < classes.count ? classes[index + 1] : nil
        let prior: WordBreakClass? = index >= 2 ? classes[index - 2] : nil
        // WB5, WB8, WB9, WB10: letters and digits in any order.
        if left.isLetterOrDigit && right.isLetterOrDigit { return false }
        // WB6, WB7: a period, apostrophe or middle dot between letters.
        if left.isLetter && right.joinsLetters && next?.isLetter == true { return false }
        if prior?.isLetter == true && left.joinsLetters && right.isLetter { return false }
        // WB7a, WB7b, WB7c: Hebrew letters with a quotation mark.
        if left == .hebrewLetter && right == .singleQuote { return false }
        if left == .hebrewLetter && right == .doubleQuote && next == .hebrewLetter { return false }
        if prior == .hebrewLetter && left == .doubleQuote && right == .hebrewLetter { return false }
        // WB11, WB12: a comma, period or apostrophe between digits.
        if left == .digit && right.joinsDigits && next == .digit { return false }
        if prior == .digit && left.joinsDigits && right == .digit { return false }
        // WB13: katakana runs. Hiragana runs too, which UAX #29 leaves to a
        // dictionary; one word per run is nearer ICU's count than one per kana.
        if left == .katakana && right == .katakana { return false }
        if left == .hiragana && right == .hiragana { return false }
        // WB13a, WB13b: underscores and other connector punctuation.
        if right == .extendNumLet && (left.isLetterOrDigit || left == .katakana || left == .extendNumLet) {
            return false
        }
        if left == .extendNumLet && (right.isLetterOrDigit || right == .katakana) { return false }
        return true
    }
}

/// UAX #29's Word_Break classes, reduced to what the count needs, from each
/// character's first scalar (the rest are combining marks, WB4).
private enum WordBreakClass: Equatable {
    case letter, hebrewLetter, digit, katakana, hiragana, ideograph, extendNumLet
    case midLetter, midNum, midNumLet, singleQuote, doubleQuote, other

    /// Nil for a character made only of format characters, which WB4 skips.
    /// Zero width space, non-joiner and joiner are not in that class.
    init?(_ character: Character) {
        let scalars = character.unicodeScalars
        if scalars.allSatisfy({ $0.properties.generalCategory == .format && !(0x200B...0x200D).contains($0.value) }) {
            return nil
        }
        guard let scalar = scalars.first else { return nil }
        let value = scalar.value
        let category = scalar.properties.generalCategory
        if category == .decimalNumber {
            self = .digit
        } else if category == .connectorPunctuation || value == 0x202F {
            self = .extendNumLet
        } else if (0x30A0...0x30FF).contains(value) || (0x31F0...0x31FF).contains(value)
                    || (0xFF66...0xFF9F).contains(value) || (0x3031...0x3035).contains(value)
                    || value == 0x309B || value == 0x309C {
            self = .katakana
        } else if (0x3040...0x309F).contains(value) {
            self = .hiragana
        } else if scalar.properties.isIdeographic {
            self = .ideograph
        } else if (0x05D0...0x05EA).contains(value) || (0x05EF...0x05F2).contains(value)
                    || (0xFB1D...0xFB4F).contains(value) {
            self = .hebrewLetter
        } else if character.isLetter || category == .letterNumber {
            self = .letter
        } else {
            switch value {
            case 0x27: self = .singleQuote
            case 0x22: self = .doubleQuote
            case 0x2E, 0x2018, 0x2019, 0x2024, 0xFE52, 0xFF07, 0xFF0E: self = .midNumLet
            // ICU leaves the colons out of MidLetter, and so does .byWords.
            case 0xB7, 0x387, 0x55F, 0x5F4, 0x2027: self = .midLetter
            case 0x2C, 0x3B, 0x37E, 0x589, 0x60C, 0x60D, 0x66C, 0x7F8, 0x2044,
                 0xFE10, 0xFE14, 0xFE50, 0xFE54, 0xFF0C, 0xFF1B: self = .midNum
            default: self = .other
            }
        }
    }

    var isLetter: Bool { self == .letter || self == .hebrewLetter }
    var isLetterOrDigit: Bool { isLetter || self == .digit }
    var joinsLetters: Bool { self == .midLetter || self == .midNumLet || self == .singleQuote }
    var joinsDigits: Bool { self == .midNum || self == .midNumLet || self == .singleQuote }
    var isWordCharacter: Bool {
        switch self {
        case .letter, .hebrewLetter, .digit, .katakana, .hiragana, .ideograph, .extendNumLet: return true
        default: return false
        }
    }
}
