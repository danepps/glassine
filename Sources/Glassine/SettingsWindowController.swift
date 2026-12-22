import AppKit
import GlassineCore

/// Glassine ▸ Settings…. Reading and appearance choices live in the View and
/// Markdown menus; this window holds what a menu item cannot, a typed name.
@MainActor
final class SettingsWindowController: NSWindowController, NSTextFieldDelegate {
    static let shared = SettingsWindowController()

    let authorField = NSTextField(string: "")

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 110),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)

        let label = NSTextField(labelWithString: "Author name:")
        authorField.placeholderString = "No name"
        authorField.delegate = self
        authorField.setAccessibilityLabel("Author name")
        let caption = NSTextField(wrappingLabelWithString:
            "Saved with new highlights and notes in PDFs. Leave empty to add no name.")
        caption.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        caption.textColor = .secondaryLabelColor
        let grid = NSGridView(views: [[label, authorField], [NSGridCell.emptyContentView, caption]])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 6
        grid.columnSpacing = 8
        grid.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(grid)
        window.contentView = content
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            authorField.widthAnchor.constraint(equalToConstant: 300),
            caption.widthAnchor.constraint(equalToConstant: 300)
        ])
        content.layoutSubtreeIfNeeded()
        window.setContentSize(content.fittingSize)
        window.center()
        NotificationCenter.default.addObserver(self, selector: #selector(sync),
                                               name: .glassinePrefsChanged, object: nil)
        sync()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show() {
        sync()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Stored as it is typed, so closing the window or quitting loses nothing.
    /// Opening the window without typing leaves the question unanswered.
    func controlTextDidChange(_ notification: Notification) {
        Prefs.annotationAuthor = AnnotationAuthor(answer: authorField.stringValue)
    }

    func controlTextDidEndEditing(_ notification: Notification) { sync() }

    @objc private func sync() {
        // Not while typing: the stored name is trimmed, so writing it back
        // would swallow the space between a first and last name.
        guard authorField.currentEditor() == nil else { return }
        authorField.stringValue = Prefs.annotationAuthor.name ?? ""
    }
}
