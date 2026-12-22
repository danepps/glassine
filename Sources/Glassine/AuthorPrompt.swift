import AppKit
import GlassineCore
@preconcurrency import PDFKit

/// When to ask, and what each answer means. No AppKit, so tests cover it whole.
struct AuthorQuestion {
    enum Answer: Equatable {
        case addName(String)
        case noName
        /// Escape, or the sheet went away with its window.
        case dismissed

        /// The preference to store; nil leaves the question open.
        var author: AnnotationAuthor? {
            switch self {
            case .addName(let text): return AnnotationAuthor(answer: text)
            case .noName: return .noName
            case .dismissed: return nil
            }
        }
    }

    /// Set when the question is put, not when it is answered. That keeps a
    /// second window from asking too, and Escape from bringing the sheet back
    /// at every highlight until the next launch.
    private(set) var askedThisSession = false

    func shouldAsk(author: AnnotationAuthor) -> Bool {
        author == .notAsked && !askedThisSession
    }

    mutating func markAsked() { askedThisSession = true }
}

/// Asks, once, whether highlights and notes should carry the reader's name.
///
/// Only the reader's own highlight commands lead here. The highlight already
/// exists, without an author, before the sheet appears; choosing a name adds it.
@MainActor
final class AuthorPrompt {
    static let shared = AuthorPrompt()

    /// Off until the app has launched, so the sheet cannot appear in a test
    /// process, which never finishes launching.
    var isEnabled = false
    /// Replaceable so tests can answer without a sheet. The callback gets
    /// exactly one answer.
    var ask: (NSWindow, @escaping (AuthorQuestion.Answer) -> Void) -> Void = AuthorSheet.present
    private var question = AuthorQuestion()

    func highlightsAdded(_ annotations: [PDFAnnotation], in document: GlassineDocument, window: NSWindow) {
        guard isEnabled, question.shouldAsk(author: Prefs.annotationAuthor) else { return }
        // Default mode only: a context-menu color button acts while its menu
        // is still closing, and the undo group for the highlight is still open.
        RunLoop.main.perform(inModes: [.default]) { [weak self, weak document, weak window] in
            MainActor.assumeIsolated {
                guard let self, let document, let window else { return }
                self.put(annotations, in: document, window: window)
            }
        }
    }

    /// The deferred half of `highlightsAdded`.
    func put(_ annotations: [PDFAnnotation], in document: GlassineDocument, window: NSWindow) {
        // Checked again: two highlights can be waiting, or Settings answered.
        // A window that cannot take a sheet leaves the question for next time.
        guard isEnabled, question.shouldAsk(author: Prefs.annotationAuthor),
              window.attachedSheet == nil else { return }
        question.markAsked()
        ask(window) { [weak document] answer in
            guard let author = answer.author else { return }
            Prefs.annotationAuthor = author
            document?.stampAuthor(author, on: annotations)
        }
    }
}

/// A panel rather than an NSAlert, which gives Escape nothing to do unless one
/// of its buttons is Cancel. Here Escape means the question was not answered.
final class AuthorSheet: NSPanel, NSTextFieldDelegate {
    static let heading = "Add your name to highlights and notes?"
    static let explanation = "PDFs can record who made each highlight or note. Other people can see "
        + "this name if you share the file. You can change this in Settings."

    let nameField = NSTextField(string: "")
    let addButton = NSButton(title: "Add My Name", target: nil, action: nil)
    let declineButton = NSButton(title: "Don’t Add a Name", target: nil, action: nil)
    private(set) var answer = AuthorQuestion.Answer.dismissed

    static func present(on window: NSWindow, completion: @escaping (AuthorQuestion.Answer) -> Void) {
        let sheet = AuthorSheet(suggestedName: NSFullUserName())
        window.beginSheet(sheet) { _ in completion(sheet.answer) }
    }

    init(suggestedName: String) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 190),
                   styleMask: [.titled], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = Self.heading
        let headingLabel = NSTextField(wrappingLabelWithString: Self.heading)
        headingLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        let body = NSTextField(wrappingLabelWithString: Self.explanation)
        body.font = .systemFont(ofSize: 12)
        body.textColor = .secondaryLabelColor
        nameField.stringValue = suggestedName
        nameField.placeholderString = "Name"
        nameField.delegate = self
        nameField.setAccessibilityLabel("Author name")
        for (button, action) in [(addButton, #selector(addName(_:))), (declineButton, #selector(decline(_:)))] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
        }
        addButton.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), declineButton, addButton])
        buttons.spacing = 8
        let stack = NSStackView(views: [headingLabel, body, nameField, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(18, after: nameField)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        contentView = content
        NSLayoutConstraint.activate([
            stack.widthAnchor.constraint(equalToConstant: 360),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            nameField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        initialFirstResponder = nameField
        content.layoutSubtreeIfNeeded()
        setContentSize(content.fittingSize)
    }

    @objc private func addName(_ sender: Any?) { finish(.addName(nameField.stringValue)) }
    @objc private func decline(_ sender: Any?) { finish(.noName) }
    override func cancelOperation(_ sender: Any?) { finish(.dismissed) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(cancelOperation(_:)) else { return false }
        cancelOperation(nil)
        return true
    }

    private func finish(_ answer: AuthorQuestion.Answer) {
        self.answer = answer
        if let parent = sheetParent { parent.endSheet(self) } else { orderOut(nil) }
    }
}
