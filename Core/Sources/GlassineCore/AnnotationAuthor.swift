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
        // Assigning nil removes the entry PDFKit made in the initializer, and
        // neither adding to a page nor saving puts it back.
        annotation.userName = name
    }
}
