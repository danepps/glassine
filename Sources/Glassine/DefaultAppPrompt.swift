import AppKit
import GlassineCore
import UniformTypeIdentifiers

/// Offers to make Glassine the app that opens Markdown and PDF files.
///
/// macOS gives a drag-installed app no install step, and a handler the user
/// chose always beats an app's `LSHandlerRank`, so the reliable route is to
/// ask. The offer comes once, at the first launch that can act on it, and
/// Glassine ▸ Make Glassine the Default Reader… brings it back on demand.
/// LaunchServices compares handlers by bundle identifier, so the copy in
/// build/ and the copy in /Applications count as the same app.
@MainActor
enum DefaultAppPrompt {

    struct Kind: Sendable {
        let type: UTType
        /// The checkbox title.
        let label: String
        /// The same files, mid-sentence.
        let noun: String
    }

    nonisolated static let kinds = [
        Kind(type: GlassineDocument.markdownType, label: "Markdown files (.md)",
             noun: "Markdown files"),
        Kind(type: .pdf, label: "PDF files", noun: "PDF files"),
    ]

    /// Set once the first-launch offer has been answered, whatever the answer.
    /// Not set merely for showing it: a sheet whose window goes away unanswered
    /// leaves the offer for the next launch.
    static let askedKey = "defaultAppPromptShown"

    nonisolated static func isDefault(for type: UTType) -> Bool {
        guard let handler = NSWorkspace.shared.urlForApplication(toOpen: type),
              let identifier = Bundle(url: handler)?.bundleIdentifier
        else { return false }
        return identifier == Bundle.main.bundleIdentifier
    }

    nonisolated static var isDefaultForAll: Bool { kinds.allSatisfy { isDefault(for: $0.type) } }

    /// Preview builds deliberately claim no file types (build.sh sets their
    /// ranks to None), so they never ask.
    private static var isPreviewBuild: Bool {
        Bundle.main.object(forInfoDictionaryKey: "GlassinePreviewBuild") as? Bool == true
    }

    /// An app launched from a quarantined download runs from a randomized
    /// read-only copy. Registering that copy as a handler would point at a path
    /// that vanishes, so wait until it is launched from where it was installed.
    private static var isTranslocated: Bool {
        Bundle.main.bundlePath.contains("/AppTranslocation/")
    }

    /// The first-launch offer. Asks only about types some other app still
    /// opens; Not Now is an answer too, and it is not asked again.
    static func offerAtLaunchIfNeeded() {
        guard !isPreviewBuild, !isTranslocated,
              !Prefs.defaults.bool(forKey: askedKey)
        else { return }
        let missing = kinds.filter { !isDefault(for: $0.type) }
        guard !missing.isEmpty else {
            Prefs.defaults.set(true, forKey: askedKey)
            return
        }
        present(kinds: missing) { Prefs.defaults.set(true, forKey: askedKey) }
    }

    /// The menu item's entry point: offers whichever types are not yet
    /// Glassine's, or says that both already are.
    static func offerFromMenu() {
        let missing = kinds.filter { !isDefault(for: $0.type) }
        guard !missing.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "Glassine already opens Markdown and PDF files."
            alert.informativeText = "To choose a different app, select a file in the Finder, "
                + "choose File ▸ Get Info, and change Open With."
            show(alert) { _ in }
            return
        }
        present(kinds: missing)
    }

    private static func present(kinds: [Kind], answered: @escaping () -> Void = {}) {
        let alert = NSAlert()
        alert.messageText = "Open documents with Glassine?"
        alert.informativeText = "Glassine can be the app that opens these files when you "
            + "double-click them in the Finder. You can change this later with "
            + "Glassine ▸ Make Glassine the Default Reader…, or for any file with "
            + "File ▸ Get Info ▸ Open With."
        alert.addButton(withTitle: "Make Default")
        alert.addButton(withTitle: "Not Now")

        let boxes = kinds.map { kind -> NSButton in
            let box = NSButton(checkboxWithTitle: kind.label, target: nil, action: nil)
            box.state = .on
            return box
        }
        let stack = NSStackView(views: boxes)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.frame = NSRect(origin: .zero, size: stack.fittingSize)
        alert.accessoryView = stack

        show(alert) { response in
            answered()
            guard response == .alertFirstButtonReturn else { return }
            let chosen = zip(kinds, boxes).filter { $0.1.state == .on }.map(\.0)
            makeDefault(chosen)
        }
    }

    /// A sheet on whatever window is in front, so a document opened from the
    /// Finder at launch is not held up behind a modal loop; app-modal only when
    /// no window is on screen.
    private static func show(_ alert: NSAlert,
                             completion: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window = NSApp.keyWindow ?? NSApp.mainWindow
            ?? NSApp.orderedWindows.first(where: { $0.isVisible && $0.attachedSheet == nil }),
           window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(alert.runModal())
        }
    }

    /// One type at a time, stopping at the first failure so the user sees one
    /// error rather than a stack of them.
    static func makeDefault(_ kinds: [Kind]) {
        guard let kind = kinds.first else { return }
        let rest = Array(kinds.dropFirst())
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL,
                                                 toOpen: kind.type) { error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let error {
                        let alert = NSAlert(error: error)
                        alert.messageText = "Could not make Glassine the default app for "
                            + kind.noun + "."
                        alert.runModal()
                    } else {
                        makeDefault(rest)
                    }
                }
            }
        }
    }
}
