import AppKit
import GlassineCore
import Sparkle
import UniformTypeIdentifiers

extension AppearanceMode {
    /// The Mac's half of the appearance override. Core knows only the three
    /// modes; turning one into an `NSAppearance` is AppKit's business.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// Application delegate. Deliberately thin: NSDocumentController does the file
/// handling, and each window controller owns its own state.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {

    /// Sparkle. Starting the updater here (rather than lazily) lets it run its
    /// scheduled background check; `SUEnableAutomaticChecks` in Info.plist is
    /// the default, and the user's own choice overrides it thereafter. The
    /// controller is also the target of the "Check for Updates…" menu item.
    let updaterController: SPUStandardUpdaterController

    init(startingUpdater: Bool = true) {
        updaterController = SPUStandardUpdaterController(
            startingUpdater: startingUpdater, updaterDelegate: nil, userDriverDelegate: nil)
        super.init()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Install before anything asks for NSDocumentController.shared.
        _ = GlassineDocumentController()
        // Text selection on scanned pages; before any document vends a page.
        ScanSelectionPatch.install()
        // Before anything reads a preference, and so before a window exists.
        FolioMigration.runIfNeeded()
        NSApp.mainMenu = MainMenu.build(appDelegate: self)
        // The hook Prefs calls from its `appearance` setter, installed before
        // anything can write the preference.
        Prefs.applyAppearanceOverride = { mode in
            MainActor.assumeIsolated { NSApp.appearance = mode.nsAppearance }
        }
        // Apply a saved Light/Dark override before any window exists.
        NSApp.appearance = Prefs.appearance.nsAppearance
        // Instantiating the shared controller early makes Finder opens and the
        // Open Recent menu work from the first event loop pass.
        _ = NSDocumentController.shared
        // Observe sleep even before the first Markdown file is opened. The
        // offscreen WebKit view itself is still created only for a render.
        _ = MarkdownRenderer.shared
        // glassine:///path/to/file links. A GetURL Apple Event, not
        // application(_:open:), so Finder file opens stay with NSDocumentController.
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleGetURL(_:withReply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor,
                                    withReply reply: NSAppleEventDescriptor) {
        guard let raw = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue else { return }
        guard let fileURL = GlassineURL.fileURL(fromString: raw) else {
            NSSound.beep()
            return
        }
        NSDocumentController.shared.openDocument(withContentsOf: fileURL, display: true) {
            _, _, error in
            if let error { NSApp.presentError(error) }
        }
    }

    /// Set once the app is on its way out, so a window closing during quit does
    /// not flash the Recents window on the way.
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate()
        Prefs.seedRecentDocumentsIfNeeded()
        observeDocumentWindows()
        AuthorPrompt.shared.isEnabled = true
        // A file double-clicked in the Finder arrives as its own Apple Event,
        // which can be delivered either side of this method and opens its
        // document asynchronously. Checking after a beat, rather than now, is
        // what keeps the Recents window from flashing in front of it.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.launchCheckDelay) { [weak self] in
            self?.showRecentsIfNoDocuments()
        }
        // Later still, so a document opened from the Finder has its window to
        // carry the sheet rather than having it land on a Recents window that
        // is about to go away.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.defaultAppOfferDelay) {
            MainActor.assumeIsolated { DefaultAppPrompt.offerAtLaunchIfNeeded() }
        }
    }

    private static let launchCheckDelay = 0.2
    private static let defaultAppOfferDelay = 1.0

    func applicationWillTerminate(_ notification: Notification) {
        isTerminating = true
        // AppKit closes the remaining windows after this, and each saves its
        // place as it closes; saving here does not depend on that order.
        for document in NSDocumentController.shared.documents {
            for case let reader as ReaderWindowController in document.windowControllers {
                reader.saveReadingPosition()
            }
        }
        // Opens and Recents removals are written on a background queue, which
        // the process would otherwise exit in the middle of.
        Prefs.flushRecentDocumentWrites()
    }

    /// Quit review starts before any document closes, and a document with
    /// pending highlight edits closes asynchronously -- after its window has
    /// gone, which is exactly when `windowWillClose` would otherwise bring the
    /// Recents window up in the middle of the quit. `GlassineDocumentController`
    /// flips this on when the review begins and off again if it is cancelled.
    var isQuitting: Bool {
        get { isTerminating }
        set { isTerminating = newValue }
    }

    // Launching or reopening with nothing on screen shows the Recents window,
    // not an Open panel: the reader's own files are more use than the file tree.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    /// A minimised reader is not a visible window to AppKit, but it is a
    /// document the reader has open: the Dock click is for bringing it back,
    /// not for the Recents window.
    func applicationShouldHandleReopen(_ sender: NSApplication,
                                       hasVisibleWindows flag: Bool) -> Bool {
        if !flag && !ReaderWindowController.anyWindowIsOpen { RecentsWindowController.shared.show() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: Recents

    @objc func showRecents(_ sender: Any?) {
        RecentsWindowController.shared.show()
    }

    /// File ▸ New Tab has an explicit app-level target because there may be no
    /// reader controller in the responder chain: the launch picker and the
    /// no-window state must open the same start tab as a reader's "+" button.
    @objc func newTab(_ sender: Any?) {
        StartTabWindowController.presentFromCurrentContext()
    }

    private func observeDocumentWindows() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(windowDidBecomeKey(_:)),
                           name: NSWindow.didBecomeKeyNotification, object: nil)
        center.addObserver(self, selector: #selector(windowWillClose(_:)),
                           name: NSWindow.willCloseNotification, object: nil)
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        guard isReaderWindow(notification.object) else { return }
        RecentsWindowController.shared.hide()
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard isReaderWindow(notification.object) else { return }
        // The window is still on screen at this point, and closing one tab of a
        // multi-tab window closes a window too -- so ask on the next turn,
        // when what is left is what is really left.
        DispatchQueue.main.async { [weak self] in
            self?.showRecentsIfNoDocuments()
        }
    }

    private func isReaderWindow(_ object: Any?) -> Bool {
        (object as? NSWindow)?.tabbingIdentifier == ReaderWindowController.tabbingIdentifier
    }

    private func showRecentsIfNoDocuments() {
        guard !isTerminating, !ReaderWindowController.anyWindowIsOpen else { return }
        RecentsWindowController.shared.show()
    }

    // MARK: Settings

    @MainActor
    @objc func showSettings(_ sender: Any?) {
        SettingsWindowController.shared.show()
    }

    // MARK: About and acknowledgments

    /// The standard About panel, with a credits line naming the bundled
    /// open-source components and where their licenses are. The colour is set
    /// explicitly because the panel draws credits in whatever colour the
    /// attributed string carries, and plain black is unreadable in dark mode.
    @objc func showAboutPanel(_ sender: Any?) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let credits = NSAttributedString(
            string: "Includes Sparkle, Swift Markdown and cmark-gfm. "
                + "Help ▸ Acknowledgments has their licenses.",
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    /// Opens the bundled licenses (Support/Acknowledgments.txt, copied in by
    /// build.sh) in the user's default text viewer.
    @objc func showAcknowledgments(_ sender: Any?) {
        guard let url = Bundle.main.url(forResource: "Acknowledgments", withExtension: "txt") else {
            NSSound.beep()
            return
        }
        NSWorkspace.shared.open(url)
    }

    /// Help ▸ Glassine Website: the product page, in the default browser.
    @objc func openWebsite(_ sender: Any?) {
        NSWorkspace.shared.open(SupportLinks.website)
    }

    /// Help ▸ Report a Problem…: a new GitHub issue with this app's version
    /// and the macOS version already filled in.
    @objc func reportProblem(_ sender: Any?) {
        NSWorkspace.shared.open(SupportLinks.reportProblemForThisApp)
    }

    // MARK: Menu actions

    @objc func setAppearance(_ sender: NSMenuItem) {
        guard let mode = AppearanceMode(rawValue: sender.tag) else { return }
        Prefs.appearance = mode
    }

    @objc func toggleInvertInDarkMode(_ sender: NSMenuItem) {
        Prefs.invertInDarkMode.toggle()
    }

    @objc func toggleKeepImageColors(_ sender: NSMenuItem) {
        Prefs.keepImageColors.toggle()
    }

    @objc func setDarkPaper(_ sender: NSMenuItem) {
        guard let paper = DarkPaper(rawValue: sender.tag) else { return }
        Prefs.darkPaper = paper
    }

    @objc func setToolbarTint(_ sender: NSMenuItem) {
        guard let tint = ToolbarTint(rawValue: sender.tag) else { return }
        Prefs.toolbarTint = tint
    }

    /// The paper levels are stages of the inversion filter, so they do nothing
    /// unless pages are actually being inverted right now.
    private var isInvertingNow: Bool {
        Prefs.invertInDarkMode
            && NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    @objc func increaseOpacity(_ sender: Any?) {
        Prefs.windowOpacity += Prefs.windowOpacityStep
    }

    @objc func decreaseOpacity(_ sender: Any?) {
        Prefs.windowOpacity -= Prefs.windowOpacityStep
    }

    @objc func toggleWindowBlur(_ sender: NSMenuItem) {
        if Prefs.windowBlur && Prefs.windowBlurStrength > 0 {
            Prefs.windowBlur = false
        } else {
            if Prefs.windowBlurStrength == 0 {
                Prefs.windowBlurStrength = Prefs.defaultWindowBlurStrength
            }
            Prefs.windowBlur = true
        }
    }

    @objc func setMarkdownStyle(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        Prefs.markdownStyle = id
    }

    @objc func setMarkdownLayout(_ sender: NSMenuItem) {
        guard let layout = MarkdownLayout(rawValue: sender.tag) else { return }
        Prefs.markdownLayout = layout
    }

    @objc func setMarkdownFontSize(_ sender: NSMenuItem) {
        Prefs.markdownFontSize = sender.tag
    }

    /// Larger/Smaller Text walk the same sizes the Text Size submenu
    /// lists, and are disabled at either end rather than wrapping around.
    @objc func increaseMarkdownFontSize(_ sender: Any?) {
        stepMarkdownFontSize(by: 1)
    }

    @objc func decreaseMarkdownFontSize(_ sender: Any?) {
        stepMarkdownFontSize(by: -1)
    }

    private func stepMarkdownFontSize(by delta: Int) {
        let sizes = Prefs.markdownFontSizes
        guard let index = sizes.firstIndex(of: Prefs.markdownFontSize) else { return }
        let next = index + delta
        guard sizes.indices.contains(next) else { return }
        Prefs.markdownFontSize = sizes[next]
    }

    /// Open ~/Library/Application Support/Glassine/Styles in the Finder, creating
    /// it the first time, so a custom stylesheet has somewhere obvious to go.
    @objc func openMarkdownStylesFolder(_ sender: NSMenuItem) {
        let folder = MarkdownStyle.folder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        NSWorkspace.shared.open(folder)
    }

    /// The Style submenu is rebuilt on every open: custom styles are files, and
    /// files appear and vanish while the app is running.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu.identifier == MainMenu.markdownStyleMenuIdentifier else { return }
        MainMenu.populateMarkdownStyleMenu(menu, appDelegate: self)
    }

    /// Hand LaunchServices this copy of Glassine as the handler for .md files.
    @MainActor
    @objc func makeDefaultMarkdownApp(_ sender: NSMenuItem) {
        DefaultAppPrompt.makeDefault(DefaultAppPrompt.kinds.filter {
            $0.type == GlassineDocument.markdownType
        })
    }

    /// Glassine ▸ Make Glassine the Default Reader…: the first-launch offer,
    /// on demand.
    @MainActor
    @objc func offerDefaultApp(_ sender: NSMenuItem) {
        DefaultAppPrompt.offerFromMenu()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(setAppearance(_:)):
            menuItem.state = (menuItem.tag == Prefs.appearance.rawValue) ? .on : .off
        case #selector(toggleInvertInDarkMode(_:)):
            menuItem.state = Prefs.invertInDarkMode ? .on : .off
        case #selector(toggleKeepImageColors(_:)):
            // Photographs only need keeping while there is an inversion to keep
            // them out of.
            menuItem.state = Prefs.keepImageColors ? .on : .off
            return isInvertingNow
        case #selector(setDarkPaper(_:)):
            menuItem.state = (menuItem.tag == Prefs.darkPaper.rawValue) ? .on : .off
            return isInvertingNow
        case #selector(setToolbarTint(_:)):
            menuItem.state = menuItem.tag == Prefs.toolbarTint.rawValue ? .on : .off
        case #selector(toggleWindowBlur(_:)):
            menuItem.state = Prefs.windowBlur && Prefs.windowBlurStrength > 0 ? .on : .off
            // Nothing to blur behind an opaque window.
            return Prefs.hasWindowTransparency
        case #selector(increaseOpacity(_:)):
            return Prefs.windowOpacity < Prefs.maxWindowOpacity
        case #selector(decreaseOpacity(_:)):
            return Prefs.windowOpacity > Prefs.minWindowOpacity
        case #selector(setMarkdownStyle(_:)):
            let id = menuItem.representedObject as? String
            menuItem.state = (id == Prefs.markdownStyle) ? .on : .off
        case #selector(setMarkdownLayout(_:)):
            menuItem.state = (menuItem.tag == Prefs.markdownLayout.rawValue) ? .on : .off
        case #selector(setMarkdownFontSize(_:)):
            menuItem.state = (menuItem.tag == Prefs.markdownFontSize) ? .on : .off
        case #selector(increaseMarkdownFontSize(_:)):
            return Prefs.markdownFontSize != Prefs.markdownFontSizes.last
        case #selector(decreaseMarkdownFontSize(_:)):
            return Prefs.markdownFontSize != Prefs.markdownFontSizes.first
        case #selector(makeDefaultMarkdownApp(_:)):
            menuItem.state = DefaultAppPrompt.isDefault(for: GlassineDocument.markdownType) ? .on : .off
        case #selector(offerDefaultApp(_:)):
            menuItem.state = DefaultAppPrompt.isDefaultForAll ? .on : .off
        default:
            break
        }
        return true
    }
}

/// Folio became Glassine, which means a new bundle identifier and so a new
/// preferences domain and a new Application Support folder. On first launch
/// only, the settings a reader would notice losing are carried across. Nothing
/// on the Folio side is ever removed: the old app keeps working if it is still
/// installed, and this is safe to have run more than once.
enum FolioMigration {

    private static let oldDomain = "com.epps.Folio"
    private static let doneKey = "migratedFromFolio"

    /// Sparkle's own `SU*` keys are deliberately not among these. Their update
    /// history belongs to Folio's feed, and Glassine polls a different one.
    private static let keys = [
        "invertInDarkMode",
        "appearance",
        "lastPositions",
        "markdownStyle",
        "markdownFontSize",
        "markdownLayout",
        "sidebarMode",
        "windowOpacity",
        "windowBlur",
        "NSWindow Frame ReaderWindow"
    ]

    static func runIfNeeded() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: doneKey) == nil,
              let old = defaults.persistentDomain(forName: oldDomain)
        else { return }

        for key in keys {
            if let value = old[key] { defaults.set(value, forKey: key) }
        }
        copyStyles()
        defaults.set(true, forKey: doneKey)
    }

    /// ~/Library/Application Support/Folio/Styles holds whatever custom
    /// stylesheets the reader wrote; copy the folder wholesale, never move it.
    private static func copyStyles() {
        let fm = FileManager.default
        let destination = MarkdownStyle.folder
        let source = destination
            .deletingLastPathComponent()      // .../Glassine
            .deletingLastPathComponent()      // .../Application Support
            .appendingPathComponent("Folio/Styles", isDirectory: true)
        guard fm.fileExists(atPath: source.path),
              !fm.fileExists(atPath: destination.path)
        else { return }
        try? fm.createDirectory(at: destination.deletingLastPathComponent(),
                                withIntermediateDirectories: true)
        try? fm.copyItem(at: source, to: destination)
    }
}

extension Prefs {
    /// First launch after the recents list arrived: adopt whatever
    /// NSDocumentController remembers, then any file with a saved reading
    /// position it did not mention. The second source matters because the
    /// system recent-documents list is empty whenever macOS is set to keep no
    /// recent items, while the position table is Glassine's own and dated.
    ///
    /// Mac-side, because NSDocumentController is: Core keeps the storage and
    /// the seeded-flag key, this supplies the one list it cannot reach.
    ///
    /// Only the list itself is read here, because NSDocumentController belongs
    /// to the main thread. Checking up to 530 paths for existence is not: one on
    /// a disconnected share can block for the OS timeout. That runs on the
    /// recents queue, ahead of the first reload and of any open noted after
    /// this, so the first rows a picker receives already include the seeded
    /// entries and a later open still lands on top of them.
    @MainActor
    static func seedRecentDocumentsIfNeeded() {
        guard defaults.object(forKey: recentDocumentsSeededKey) == nil else { return }
        defaults.set(true, forKey: recentDocumentsSeededKey)
        guard recentDocuments.isEmpty else { return }

        let systemRecents = NSDocumentController.shared.recentDocumentURLs
        performAfterRecentDocumentWrites {
            let fm = FileManager.default
            var seen = Set<String>()
            var seeded: [RecentDocument] = []

            for url in systemRecents {
                let path = url.standardizedFileURL.path
                guard fm.fileExists(atPath: path), seen.insert(path).inserted else { continue }
                seeded.append(entry(forSeeding: URL(fileURLWithPath: path)))
            }
            for path in positionedPaths() where !seen.contains(path) && fm.fileExists(atPath: path) {
                seen.insert(path)
                seeded.append(entry(forSeeding: URL(fileURLWithPath: path)))
            }

            // The two sources are each in their own order, so sort the whole
            // thing. The store still rechecks emptiness, so an open noted before
            // this was queued is kept and the seed is dropped, as it always was.
            seedRecentDocuments(seeded.sorted { $0.lastOpened > $1.lastOpened })
        }
    }

    /// Deliberately no bookmark: making one reads the file, and doing that for
    /// thirty files during launch draws a privacy prompt for every protected
    /// folder they sit in, before the reader has asked for anything. A seeded
    /// entry earns its bookmark the first time it is actually opened.
    private static func entry(forSeeding url: URL) -> RecentDocument {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
        return RecentDocument(path: url.path,
                              bookmark: nil,
                              lastOpened: lastAccess(for: url) ?? modified ?? .distantPast,
                              pageCount: nil)
    }
}
