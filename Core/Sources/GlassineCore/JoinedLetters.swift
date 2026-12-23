/// The Latin ligatures that Unicode has characters for, taken apart.
///
/// A font with a glyph for "ffi" may have it stand in a PDF for the single
/// character U+FB03 rather than for the three letters. PDFKit passes that on,
/// so the text looks right and is not: pasted elsewhere, a spelling checker
/// rejects it and a search for "official" may not find it. The Ink style's
/// Iowan Old Style does this, and so do many PDFs from elsewhere.
///
/// Only these seven. Full compatibility normalisation would also flatten
/// superscripts, fractions and full-width letters, which mean something.
public enum JoinedLetters {
    public static func apart(_ text: String) -> String {
        guard text.utf16.contains(where: { letters($0) != nil }) else { return text }
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if let unit = UInt16(exactly: scalar.value), let letters = letters(unit) {
                out.append(contentsOf: letters.unicodeScalars)
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// The letters a ligature stands for, or nil for any other character. Each
    /// of the seven is one UTF-16 unit, and no half of a surrogate pair is one.
    static func letters(_ unit: UInt16) -> String? {
        switch unit {
        case 0xFB00: "ff"
        case 0xFB01: "fi"
        case 0xFB02: "fl"
        case 0xFB03: "ffi"
        case 0xFB04: "ffl"
        case 0xFB05, 0xFB06: "st"
        default: nil
        }
    }
}
