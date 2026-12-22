import AppKit
import GlassineCore
import PDFKit
import Sparkle

/// The whole menu bar, built in code. Items use a nil target so they travel the
/// responder chain (PDFView, the window controller, the document, the app) and
/// disable themselves automatically when nothing implements them.
enum MainMenu {

    static func build(appDelegate: AppDelegate) -> NSMenu {
        let main = NSMenu()

        main.addItem(submenu(appMenu(appDelegate: appDelegate)))
        main.addItem(submenu(fileMenu(appDelegate: appDelegate)))
        main.addItem(submenu(editMenu()))
        main.addItem(submenu(viewMenu(appDelegate: appDelegate)))
        main.addItem(submenu(markdownMenu(appDelegate: appDelegate)))
        main.addItem(submenu(goMenu()))

        let windows = windowMenu()
        main.addItem(submenu(windows))
        NSApp.windowsMenu = windows

        let help = NSMenu(title: "Help")
        add(help, "Glassine Website", #selector(AppDelegate.openWebsite(_:)),
            target: appDelegate)
        add(help, "Report a Problem…", #selector(AppDelegate.reportProblem(_:)),
            target: appDelegate)
        help.addItem(.separator())
        add(help, "Acknowledgments", #selector(AppDelegate.showAcknowledgments(_:)),
            target: appDelegate)
        main.addItem(submenu(help))
        NSApp.helpMenu = help

        return main
    }

    // MARK: Builders

    private static let upArrowKey = String(UnicodeScalar(NSUpArrowFunctionKey)!)
    private static let downArrowKey = String(UnicodeScalar(NSDownArrowFunctionKey)!)

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    @discardableResult
    private static func add(
        _ menu: NSMenu,
        _ title: String,
        _ action: Selector?,
        key: String = "",
        modifiers: NSEvent.ModifierFlags = .command,
        target: AnyObject? = nil,
        tag: Int = 0
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !key.isEmpty { item.keyEquivalentModifierMask = modifiers }
        item.target = target
        item.tag = tag
        menu.addItem(item)
        return item
    }

    // MARK: Menus

    private static func appMenu(appDelegate: AppDelegate) -> NSMenu {
        let menu = NSMenu(title: "Glassine")
        add(menu, "About Glassine", #selector(AppDelegate.showAboutPanel(_:)), target: appDelegate)
        menu.addItem(.separator())
        // Explicit target: Sparkle's controller is not in the responder chain.
        add(menu, "Check for Updates…",
            #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
            target: appDelegate.updaterController)
        add(menu, "Settings…", #selector(AppDelegate.showSettings(_:)), key: ",", target: appDelegate)
        // Checked once Glassine opens both Markdown and PDF files.
        add(menu, "Make Glassine the Default Reader…",
            #selector(AppDelegate.offerDefaultApp(_:)), target: appDelegate)
        menu.addItem(.separator())
        add(menu, "Hide Glassine", #selector(NSApplication.hide(_:)), key: "h")
        add(menu, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)),
            key: "h", modifiers: [.command, .option])
        add(menu, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
        menu.addItem(.separator())
        add(menu, "Quit Glassine", #selector(NSApplication.terminate(_:)), key: "q")
        return menu
    }

    private static func fileMenu(appDelegate: AppDelegate) -> NSMenu {
        let menu = NSMenu(title: "File")
        add(menu, "Open…", #selector(NSDocumentController.openDocument(_:)), key: "o")
        // Explicit target: the Recents window is the app's, not a document's.
        add(menu, "Recents…", #selector(AppDelegate.showRecents(_:)),
            key: "o", modifiers: [.command, .shift], target: appDelegate)

        // AppKit populates and maintains this submenu once it contains the
        // standard "Clear Menu" item.
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        let recentMenu = NSMenu(title: "Open Recent")
        add(recentMenu, "Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:)))
        recent.submenu = recentMenu
        menu.addItem(recent)

        menu.addItem(.separator())
        add(menu, "New Tab", #selector(AppDelegate.newTab(_:)), key: "t", target: appDelegate)
        add(menu, "Close", #selector(NSWindow.performClose(_:)), key: "w")
        add(menu, "Save", #selector(NSDocument.save(_:)), key: "s")
        add(menu, "Save As…", #selector(NSDocument.saveAs(_:)), key: "s", modifiers: [.command, .shift])
        menu.addItem(.separator())
        // PDFView implements printDocument: itself, bypassing our output copy
        // and Markdown pagination. Use a reader-owned action through the chain.
        add(menu, "Print…", #selector(ReaderWindowController.printReaderDocument(_:)), key: "p")
        menu.addItem(.separator())
        // ⇧⌘E because ⌘E is Use Selection for Find.
        add(menu, "Export as PDF…", #selector(GlassineDocument.exportAsPDF(_:)),
            key: "e", modifiers: [.command, .shift])
        add(menu, "Export Highlights as Markdown…", #selector(GlassineDocument.exportHighlightsAsMarkdown(_:)))
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        // Standard items with nil targets: the responder chain (search field,
        // page field, PDFView) supplies and validates each one.
        add(menu, "Undo", Selector(("undo:")), key: "z")
        add(menu, "Redo", Selector(("redo:")), key: "z", modifiers: [.command, .shift])
        menu.addItem(.separator())
        add(menu, "Cut", #selector(NSText.cut(_:)), key: "x")
        add(menu, "Copy", #selector(NSText.copy(_:)), key: "c")
        // The reader's Copy re-flows the selection; this is PDFKit's own, line
        // breaks and line-end hyphens and all. Nil target like its neighbours,
        // so only a view that implements it (the PDFView) enables it.
        add(menu, "Copy Without Cleanup", #selector(ReaderPDFView.copyRaw(_:)),
            key: "c", modifiers: [.command, .option])
        add(menu, "Paste", #selector(NSText.paste(_:)), key: "v")
        add(menu, "Delete", #selector(NSText.delete(_:)))
        add(menu, "Select All", #selector(NSText.selectAll(_:)), key: "a")
        menu.addItem(.separator())
        add(menu, "Highlight", #selector(ReaderPDFView.highlightSelection(_:)),
            key: "h", modifiers: [.command, .shift])
        let highlightColors = NSMenu(title: "Highlight in")
        for color in HighlightColor.allCases {
            add(highlightColors, color.title, #selector(ReaderPDFView.highlightSelection(_:)), tag: color.rawValue)
        }
        menu.addItem(submenu(highlightColors))
        add(menu, "Remove Author Names from Annotations…", #selector(GlassineDocument.removeAuthorNames(_:)))
        menu.addItem(.separator())
        add(menu, "Find…", #selector(ReaderWindowController.focusSearch(_:)), key: "f")
        add(menu, "Find Next", #selector(ReaderWindowController.findNext(_:)), key: "g")
        add(menu, "Find Previous", #selector(ReaderWindowController.findPrevious(_:)), key: "g",
            modifiers: [.command, .shift])
        add(menu, "Use Selection for Find", #selector(ReaderWindowController.useSelectionForFind(_:)), key: "e")
        return menu
    }

    private static func viewMenu(appDelegate: AppDelegate) -> NSMenu {
        // Must be titled "View": AppKit appends the tab-bar items (Show Tab Bar,
        // Show All Tabs) to the menu with this title.
        let menu = NSMenu(title: "View")
        add(menu, "Show Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)),
            key: "s", modifiers: [.command, .control])
        // Preview's shortcuts for the same two panes.
        add(menu, "Thumbnails", #selector(ReaderWindowController.showThumbnails(_:)),
            key: "2", modifiers: [.command, .option])
        add(menu, "Table of Contents", #selector(ReaderWindowController.showOutline(_:)),
            key: "3", modifiers: [.command, .option])
        add(menu, "Search Results", #selector(ReaderWindowController.showSearchResults(_:)),
            key: "4", modifiers: [.command, .option])
        add(menu, "Highlights", #selector(ReaderWindowController.showHighlights(_:)),
            key: "5", modifiers: [.command, .option])
        menu.addItem(.separator())
        add(menu, "Zoom In", #selector(PDFView.zoomIn(_:)), key: "=")
        add(menu, "Zoom Out", #selector(PDFView.zoomOut(_:)), key: "-")
        add(menu, "Zoom to Fit", #selector(ReaderViewController.zoomToFit(_:)), key: "0")
        add(menu, "Actual Size", #selector(ReaderViewController.actualSize(_:)), key: "1")
        menu.addItem(.separator())
        add(menu, "Reader Mode", #selector(ReaderWindowController.toggleReaderMode(_:)),
            key: "r", modifiers: [.command, .option])
        add(menu, "Reader Mode Margins…", #selector(ReaderWindowController.showReaderModeMargins(_:)))
        menu.addItem(.separator())

        menu.addItem(submenu(appearanceMenu(appDelegate: appDelegate)))

        menu.addItem(.separator())
        add(menu, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)),
            key: "f", modifiers: [.command, .control])
        return menu
    }

    /// App-wide visual preferences live together, regardless of whether they
    /// affect the page, the shared window background, or both.
    private static func appearanceMenu(appDelegate: AppDelegate) -> NSMenu {
        let menu = NSMenu(title: "Appearance")
        add(menu, "System", #selector(AppDelegate.setAppearance(_:)),
            target: appDelegate, tag: AppearanceMode.system.rawValue)
        add(menu, "Light", #selector(AppDelegate.setAppearance(_:)),
            target: appDelegate, tag: AppearanceMode.light.rawValue)
        add(menu, "Dark", #selector(AppDelegate.setAppearance(_:)),
            target: appDelegate, tag: AppearanceMode.dark.rawValue)
        menu.addItem(.separator())
        add(menu, "Invert Page Colors in Dark Mode",
            #selector(AppDelegate.toggleInvertInDarkMode(_:)), target: appDelegate)
        add(menu, "Keep Image Colors",
            #selector(AppDelegate.toggleKeepImageColors(_:)), target: appDelegate)
        let paperMenu = NSMenu(title: "Dark Paper")
        for paper in [DarkPaper.black, .charcoal, .gray] {
            add(paperMenu, paper.title, #selector(AppDelegate.setDarkPaper(_:)),
                target: appDelegate, tag: paper.rawValue)
        }
        menu.addItem(submenu(paperMenu))
        menu.addItem(DarkModeBrightnessMenu.makeMenuItem())
        menu.addItem(DarkModeBrightnessMenu.makeResetMenuItem())
        menu.addItem(.separator())

        let tintMenu = NSMenu(title: "Toolbar Tint")
        for color in ToolbarTint.allCases {
            let item = add(tintMenu, color.title, #selector(AppDelegate.setToolbarTint(_:)),
                           target: appDelegate, tag: color.rawValue)
            let swatch = WindowChrome.backgroundColor(dark: false, tint: color)
            item.image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
                swatch.setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3).fill()
                return true
            }
        }
        menu.addItem(submenu(tintMenu))
        for target in [WindowAppearanceSliderView.Target.document, .interface] {
            let opacity = NSMenuItem(title: target.title, action: nil, keyEquivalent: "")
            opacity.view = WindowAppearanceSliderView(target: target)
            menu.addItem(opacity)
        }
        add(menu, "Increase Document Opacity", #selector(AppDelegate.increaseOpacity(_:)),
            key: upArrowKey, modifiers: [.command, .option], target: appDelegate)
        add(menu, "Decrease Document Opacity", #selector(AppDelegate.decreaseOpacity(_:)),
            key: downArrowKey, modifiers: [.command, .option], target: appDelegate)
        menu.addItem(.separator())
        add(menu, "Blur Behind Window", #selector(AppDelegate.toggleWindowBlur(_:)),
            target: appDelegate)
        let blur = NSMenuItem(title: "Blur Strength", action: nil, keyEquivalent: "")
        blur.view = WindowAppearanceSliderView(target: .blur)
        menu.addItem(blur)
        return menu
    }

    /// Everything that only means something for a Markdown document, in one
    /// top-level menu rather than buried in View: the layout, the stylesheet,
    /// the type size, the export, and the LaunchServices association. The
    /// preference items are deliberately not restricted to a Markdown document
    /// being front -- a setting made with a PDF on screen applies to the next
    /// Markdown file opened, and disabling them would hide the feature.
    private static func markdownMenu(appDelegate: AppDelegate) -> NSMenu {
        let menu = NSMenu(title: "Markdown")
        for layout in [MarkdownLayout.pages, .continuous] {
            add(menu, layout.title, #selector(AppDelegate.setMarkdownLayout(_:)),
                target: appDelegate, tag: layout.rawValue)
        }
        menu.addItem(.separator())

        let style = NSMenuItem(title: "Style", action: nil, keyEquivalent: "")
        let styleMenu = NSMenu(title: "Style")
        // Rebuilt every time it opens, so a .css file dropped into the Styles
        // folder appears without a relaunch.
        styleMenu.identifier = markdownStyleMenuIdentifier
        styleMenu.delegate = appDelegate
        populateMarkdownStyleMenu(styleMenu, appDelegate: appDelegate)
        style.submenu = styleMenu
        menu.addItem(style)

        menu.addItem(.separator())
        let textSize = NSMenuItem(title: "Text Size", action: nil, keyEquivalent: "")
        let textSizeMenu = NSMenu(title: "Text Size")
        for size in Prefs.markdownFontSizes {
            add(textSizeMenu, "\(size) pt", #selector(AppDelegate.setMarkdownFontSize(_:)),
                target: appDelegate, tag: size)
        }
        textSize.submenu = textSizeMenu
        menu.addItem(textSize)
        // The same sizes the submenu lists, stepped one at a time; ⌥⌘ so
        // they cannot be mistaken for View's ⌘= / ⌘- page zoom.
        add(menu, "Larger Text", #selector(AppDelegate.increaseMarkdownFontSize(_:)),
            key: "=", modifiers: [.command, .option], target: appDelegate)
        add(menu, "Smaller Text", #selector(AppDelegate.decreaseMarkdownFontSize(_:)),
            key: "-", modifiers: [.command, .option], target: appDelegate)

        menu.addItem(.separator())
        // The File menu keeps its own copy of this item; both are the same
        // nil-target action, so the document validates them together.
        add(menu, "Export as PDF…", #selector(GlassineDocument.exportAsPDF(_:)),
            key: "e", modifiers: [.command, .shift])

        menu.addItem(.separator())
        // Explicit target: the app delegate is in the responder chain, but only
        // behind the document, and this item is about the app, not a document.
        add(menu, "Open Markdown Files with Glassine by Default",
            #selector(AppDelegate.makeDefaultMarkdownApp(_:)), target: appDelegate)
        return menu
    }

    /// Marks the one menu the app delegate rebuilds in `menuNeedsUpdate`.
    static let markdownStyleMenuIdentifier = NSUserInterfaceItemIdentifier("glassine.markdownStyle")

    /// Fill Markdown ▸ Style: the built-ins, then whatever `.css` files
    /// are in the Styles folder right now, then the way to that folder. The
    /// style's id rides on `representedObject`, since ids are strings and a
    /// menu item's tag is not.
    static func populateMarkdownStyleMenu(_ menu: NSMenu, appDelegate: AppDelegate) {
        menu.removeAllItems()
        let action = #selector(AppDelegate.setMarkdownStyle(_:))
        for style in MarkdownStyle.builtIns {
            add(menu, style.title, action, target: appDelegate).representedObject = style.id
        }
        let custom = MarkdownStyle.customStyles()
        if !custom.isEmpty {
            menu.addItem(.separator())
            for style in custom {
                add(menu, style.title, action, target: appDelegate).representedObject = style.id
            }
        }
        menu.addItem(.separator())
        add(menu, "Open Styles Folder…",
            #selector(AppDelegate.openMarkdownStylesFolder(_:)), target: appDelegate)
    }

    private static func goMenu() -> NSMenu {
        let menu = NSMenu(title: "Go")
        add(menu, "Previous Page", #selector(PDFView.goToPreviousPage(_:)))
        add(menu, "Next Page", #selector(PDFView.goToNextPage(_:)))
        add(menu, "First Page", #selector(PDFView.goToFirstPage(_:)))
        add(menu, "Last Page", #selector(PDFView.goToLastPage(_:)))
        menu.addItem(.separator())
        add(menu, "Go to Page…", #selector(ReaderWindowController.focusPageField(_:)), key: "g",
            modifiers: [.command, .option])
        menu.addItem(.separator())
        add(menu, "Back", #selector(PDFView.goBack(_:)), key: "[")
        add(menu, "Forward", #selector(PDFView.goForward(_:)), key: "]")
        return menu
    }

    /// Must stay titled "Window", and stay `NSApp.windowsMenu`: AppKit appends
    /// the open-window list to it. Appearance lives under View instead.
    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        add(menu, "Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m")
        add(menu, "Zoom", #selector(NSWindow.performZoom(_:)))
        menu.addItem(.separator())
        add(menu, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        return menu
    }
}

/// Window appearance sliders: caption, slider, live percentage. A menu item
/// with a custom view draws none of the usual chrome, so the leading inset is
/// hand-matched to the title inset of the plain items around it.
final class WindowAppearanceSliderView: NSView {
    enum Target {
        case document, interface, blur

        var title: String {
            switch self {
            case .document: return "Document Opacity"
            case .interface: return "Toolbar & Tabs Opacity"
            case .blur: return "Blur Strength"
            }
        }

        var value: Double {
            get {
                switch self {
                case .document: return Prefs.windowOpacity
                case .interface: return Prefs.interfaceOpacity
                case .blur: return Prefs.windowBlur ? Prefs.windowBlurStrength : 0
                }
            }
            nonmutating set {
                switch self {
                case .document: Prefs.windowOpacity = newValue
                case .interface: Prefs.interfaceOpacity = newValue
                case .blur:
                    Prefs.windowBlurStrength = newValue
                    if newValue > 0 && !Prefs.windowBlur { Prefs.windowBlur = true }
                }
            }
        }
    }

    private let target: Target
    private let slider = NSSlider()
    private let percentLabel = NSTextField(labelWithString: "100%")
    private var isApplyingSliderValue = false

    init(target: Target) {
        self.target = target
        super.init(frame: .zero)

        let menuFont = NSFont.menuFont(ofSize: 0)
        let caption = NSTextField(labelWithString: target.title)
        caption.font = menuFont
        caption.textColor = .labelColor
        percentLabel.font = NSFont.monospacedDigitSystemFont(ofSize: menuFont.pointSize,
                                                             weight: .regular)
        percentLabel.textColor = .labelColor
        percentLabel.alignment = .right

        slider.minValue = target == .blur ? 0 : Prefs.minWindowOpacity
        slider.maxValue = Prefs.maxWindowOpacity
        slider.isContinuous = true
        slider.controlSize = .small
        slider.target = self
        slider.action = #selector(sliderMoved)
        slider.setAccessibilityLabel(target.title)
        if target == .blur {
            slider.toolTip = "Off at 0%; normal at 50%; strongest at 100%. Independent of opacity."
        }

        for subview in [caption, slider, percentLabel] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24),
            caption.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            caption.centerYAnchor.constraint(equalTo: centerYAnchor),
            caption.widthAnchor.constraint(equalToConstant:
                ceil(Target.interface.title.size(withAttributes: [.font: menuFont]).width)),
            slider.leadingAnchor.constraint(equalTo: caption.trailingAnchor, constant: 10),
            slider.centerYAnchor.constraint(equalTo: centerYAnchor),
            slider.widthAnchor.constraint(equalToConstant: 150),
            percentLabel.leadingAnchor.constraint(equalTo: slider.trailingAnchor, constant: 10),
            percentLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            percentLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 38),
            percentLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)
        ])

        // A menu sizes an item's view from its frame, not its constraints.
        frame = NSRect(origin: .zero, size: fittingSize)
        NotificationCenter.default.addObserver(self, selector: #selector(sync),
                                               name: .glassinePrefsChanged, object: nil)
        sync()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// The menu builds a fresh window every time it opens, so this is where the
    /// row picks up an opacity the keyboard shortcuts changed behind its back.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { sync() }
    }

    @objc private func sync() {
        // Preference notifications are synchronous. Do not feed rounded
        // saved values back into the cell while it is sending a drag update.
        guard !isApplyingSliderValue else { return }
        let enabled = target != .blur || Prefs.hasWindowTransparency
        if slider.isEnabled != enabled { slider.isEnabled = enabled }
        if slider.doubleValue != target.value { slider.doubleValue = target.value }
        showPercent(target.value)
    }

    private func showPercent(_ value: Double) {
        percentLabel.stringValue = target == .blur && value == 0
            ? "Off" : "\(Int((value * 100).rounded()))%"
    }

    @objc private func sliderMoved() {
        isApplyingSliderValue = true
        defer { isApplyingSliderValue = false }
        target.value = slider.doubleValue
        showPercent(target.value)
    }
}
