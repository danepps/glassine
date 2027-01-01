import AppKit
import GlassineCore
import PDFKit

/// Edit ▸ Remove Author Names from Annotations…: every annotation in the PDF,
/// whatever its kind and whichever program made it, loses its author entry and
/// nothing else. The document's own properties are not touched.
extension GlassineDocument {
    private var annotationsWithAuthorEntry: [PDFAnnotation] {
        guard kind == .pdf, let pdf, !pdf.isLocked else { return [] }
        return (0..<pdf.pageCount).flatMap { pdf.page(at: $0)?.annotations ?? [] }
            .filter { $0.authorEntry != nil }
    }

    /// Annotations that name an author. A pop-up repeats the name of the note
    /// it belongs to, so it counts only when nothing else has one.
    var authorNameCount: Int {
        let named = annotationsWithAuthorEntry.filter { $0.authorEntry?.isEmpty == false }
        let parents = named.filter { $0.type != "Popup" }
        return parents.isEmpty ? named.count : parents.count
    }

    /// Asked whenever the Edit menu opens, so computed once until it can change.
    var hasAuthorNames: Bool {
        if let cachedHasAuthorNames { return cachedHasAuthorNames }
        guard kind == .pdf, let pdf, !pdf.isLocked else { return false }
        let found = (0..<pdf.pageCount).contains { index in
            pdf.page(at: index)?.annotations.contains { $0.authorEntry?.isEmpty == false } == true
        }
        cachedHasAuthorNames = found
        return found
    }

    static func authorRemovalQuestion(count: Int) -> String {
        "Remove the author name from \(count) \(count == 1 ? "highlight or note" : "highlights and notes") in this document?"
    }

    @objc func removeAuthorNames(_ sender: Any?) {
        let count = authorNameCount
        guard canEditHighlights, count > 0, let reviewed = pdf,
              let window = windowControllers.first?.window else { return }
        let alert = NSAlert()
        alert.messageText = Self.authorRemovalQuestion(count: count)
        alert.informativeText = count == 1 ? "The annotation itself is kept." : "The annotations themselves are kept."
        alert.addButton(withTitle: "Remove Names")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self, weak reviewed] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            // A disk reload while the sheet was up can change the annotations.
            guard let reviewed, self.pdf === reviewed else {
                self.removeAuthorNames(nil)
                return
            }
            self.clearAuthorNames()
        }
    }

    /// One undoable change. Blank entries go too, so no `/T` is left behind.
    func clearAuthorNames() {
        guard canEditHighlights, hasAuthorNames else { return }
        setAuthorEntries(annotationsWithAuthorEntry.map { ($0, nil) })
    }

    private func setAuthorEntries(_ changes: [(annotation: PDFAnnotation, author: String?)]) {
        let previous = changes.map { (annotation: $0.annotation, author: $0.annotation.authorEntry) }
        undoManager?.registerUndo(withTarget: self) { $0.setAuthorEntries(previous) }
        undoManager?.setActionName("Remove Author Names")
        for change in changes { change.annotation.authorEntry = change.author }
        cachedHasAuthorNames = nil
        scheduleHighlightSave()
    }
}
