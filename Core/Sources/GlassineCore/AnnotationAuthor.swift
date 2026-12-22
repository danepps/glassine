import Foundation
import PDFKit

/// The name saved as the author of a new highlight or note (`/T` in the PDF).
///
/// PDFKit fills this in by itself: `PDFAnnotation.init` sets `userName` to the
/// account's full name on the Mac (checked on macOS 27.2) and to an empty
/// string in the iOS 27.2 simulator. The name then travels with the file, so
/// Glassine writes one only when the reader has chosen it. Until the question
/// has been answered, the field is left out.
public enum AnnotationAuthor: Equatable, Sendable {
    case notAsked
    case name(String)
    case noName

    /// What a typed answer means. A blank one is a decision not to add a name.
    public init(answer: String) {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        self = trimmed.isEmpty ? .noName : .name(trimmed)
    }

    /// The name to write, or nil for no author field at all.
    public var name: String? {
        if case .name(let name) = self { return name }
        return nil
    }

    /// Every annotation Glassine creates goes through here before it is added
    /// to a page. Only for new annotations: one that is recoloured, given a
    /// note, or put back by undo keeps the author it already has.
    public func stamp(_ annotation: PDFAnnotation) {
        // Removing the entry PDFKit made in the initializer is enough: neither
        // adding to a page nor saving puts it back.
        annotation.authorEntry = name
    }
}

extension PDFAnnotation {
    /// The author entry exactly as stored: nil when there is none, "" when it
    /// is there but blank. Always nil for a form field, whose `/T` is the
    /// field's name; setting it does nothing there.
    ///
    /// Not `userName`: on an annotation read from a file, assigning nil to
    /// that leaves `/T` in the saved bytes of pop-ups and carets while
    /// reading back as nil (macOS 27.2).
    public var authorEntry: String? {
        get { type == "Widget" ? nil : value(forAnnotationKey: .textLabel) as? String }
        set {
            guard type != "Widget" else { return }
            if let newValue { setValue(newValue, forAnnotationKey: .textLabel) }
            else { removeValue(forAnnotationKey: .textLabel) }
        }
    }
}
