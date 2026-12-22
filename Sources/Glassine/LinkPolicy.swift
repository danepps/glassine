import AppKit
import GlassineCore

/// What a click on a link in a document does: one rule for real link
/// annotations and for plain-text addresses alike.
///
/// A link is part of the document, and a document can come from anyone. A
/// rendered Markdown file turns a relative link into a `file:` one, so a
/// cloned repository's README could otherwise hand `setup.command` or an
/// `.app` to LaunchServices with one click. Only web and mail addresses open
/// without a question; a file Glassine reads opens in Glassine; any other file
/// is shown in the Finder, never opened; anything else is opened only once the
/// reader has seen the whole address and said yes.
enum LinkPolicy {

    enum Action: Equatable {
        /// A web page or an email address: handed to the system as it is.
        case open(URL)
        /// A PDF or Markdown file, opened in Glassine.
        case openInGlassine(URL)
        /// Any other file or folder, selected in the Finder.
        case revealInFinder(URL)
        /// Any other scheme, opened only if the reader confirms.
        case confirm(URL)
        /// Nothing to do: a link to the document already on screen (a
        /// fragment that matched no heading), or one that names nothing.
        case ignore
    }

    static let directSchemes: Set<String> = ["http", "https", "mailto"]

    /// `document` is the file on screen, against whose folder a relative
    /// link is resolved.
    static func action(for url: URL, document: URL?) -> Action {
        guard let scheme = url.scheme?.lowercased() else {
            // A relative link, as a PDF's URI action can carry.
            guard let folder = document?.deletingLastPathComponent(),
                  let resolved = URL(string: url.relativeString, relativeTo: folder)?.absoluteURL,
                  resolved.isFileURL else { return .ignore }
            return fileAction(for: resolved, document: document)
        }
        if directSchemes.contains(scheme) { return .open(url) }
        if url.isFileURL { return fileAction(for: url, document: document) }
        // Glassine's own scheme names a file; treat it as that file.
        if scheme == GlassineURL.scheme {
            guard let file = GlassineURL.fileURL(from: url) else { return .ignore }
            return fileAction(for: file, document: document)
        }
        return .confirm(url)
    }

    private static func fileAction(for url: URL, document: URL?) -> Action {
        // A `file:` link with no full path (`file:`, `file:https://x`) names no
        // file. Its path would be read against the app's working directory,
        // or as a web address, which Foundation can refuse by crashing.
        guard url.path.hasPrefix("/") else { return .ignore }
        // Without its fragment: Glassine opens files, not places in them.
        let file = URL(fileURLWithPath: url.path).standardizedFileURL
        if let document, file.path == document.standardizedFileURL.path { return .ignore }
        return GlassineDocument.canOpen(file) ? .openInGlassine(file) : .revealInFinder(file)
    }

    /// Asks before a link of another kind is opened. Cancel is the default,
    /// so Return does not open it.
    @MainActor
    static func confirmOpening(_ url: URL, in window: NSWindow?, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = "Open this link?"
        alert.informativeText = "\(url.absoluteString)\n\nIt is not a web page or an email address, so it may open another app. Open it only if you trust this document."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Open")
        guard let window else {
            completion(alert.runModal() == .alertSecondButtonReturn)
            return
        }
        alert.beginSheetModal(for: window) { response in
            completion(response == .alertSecondButtonReturn)
        }
    }
}
