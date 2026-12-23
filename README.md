# Glassine

**[Download Glassine for Mac](https://github.com/danepps/glassine/releases/latest/download/Glassine.zip)**
(macOS 14 or later, Apple Silicon) · [glassineapp.com](https://glassineapp.com/)

Unzip it and drag Glassine to Applications. It updates itself after that.

A small, fast, native macOS reader for PDFs and Markdown. Swift + AppKit +
PDFKit, no Electron, no storyboards, and no web view on screen. Free and
MIT-licensed. Built because PDF Expert got slow.

![Glassine in dark mode showing the Supreme Court's slip opinion in Jack Daniel's Properties v. VIP Products. The page is inverted to white text on black, every instance of "Bad Spaniels" is marked in green, and the sidebar lists all 29 matches with their pages.](docs/images/reader-dark.webp)

*Dark mode inverts the page itself, so a slip opinion reads white on black.
Find marks every match and lists them all in the sidebar.*

![Glassine in light mode showing a Markdown memo about the Bad Spaniels case typeset into a Letter page with a table and a footnote. The sidebar lists the memo's headings, and a word count sits under the file name.](docs/images/reader-markdown.webp)

*A Markdown memo, typeset into pages, with the outline sidebar and a word
count in the title bar.*

## What sets it apart

- **Markdown as real pages.** A `.md` file is typeset into Letter pages (or one
  continuous column) in one of six print styles or your own CSS, then read in
  the same viewer as your PDFs: footnotes, live heading links, and long tables
  that repeat their headers across page breaks. It re-renders when the file
  changes on disk.
- **Dark mode that inverts the page, not just the window,** with black,
  charcoal or gray paper and a brightness control for reading at night.
- **Reader Mode** trims the margins off PDF pages for reading, without changing
  the file.
- **Highlights and notes** saved into the PDF, and exported as Markdown.
- **Markdown previews in Finder.** Press Space on a `.md` file to see it in
  Glassine's typography.
- **An iPad and iPhone version** of the same reader, in beta on TestFlight.
  Email [dse@danepps.com](mailto:dse@danepps.com) for an invite.

No analytics. The Mac app's only network request is its update check (Sparkle,
against this repository's feed), and Markdown documents cannot load remote
images or scripts. Highlights and notes carry an author name only if you
choose one.

## Features

- **Dark mode that inverts the page.** Follows the system appearance; in dark
  mode the PDF content itself renders light-on-dark, not just the window chrome.
  View ▸ Appearance contains the inversion toggle and System/Light/Dark choices.
  Its Dark Paper submenu picks how dark the paper is — Black, Charcoal or Gray —
  and the tinted window chrome follows the level you choose.
  Dark Mode Brightness in the same menu dims page content from 100% to 35% for
  low-light reading while keeping the chosen background. It is independent of
  window opacity and Reader Mode; Reset returns to normal brightness. The
  standard Reset Dark Mode Brightness menu item also works from the keyboard.
  Keep Image Colors, on by default, leaves photographs in their own colours
  while the page around them is inverted; charts and line art still invert
  with the text.
- **Page labels.** When a PDF numbers its pages its own way (i, ii, A-1), the
  toolbar shows the label with the physical place after it, as in
  ii (2 of 20), and Go to Page (⌥⌘G) accepts the label. A typed number that
  matches no label is the physical page.
- **Reader Mode for PDFs.** View ▸ Reader Mode (⌥⌘R) trims outer margins and
  reduces page gaps, with a consistent zoom across the document. Automatic
  detection includes text, scans, figures, footnotes and visible annotations;
  uncertain pages keep their original boundaries. Reader Mode Margins… adjusts
  automatic padding or lets you trim each edge manually. Each file remembers
  its setting, and switching modes keeps your place. Resizing fits the available
  width until you zoom manually; ⌘0 resumes fitting. Escape closes the margins
  sheet while keeping its live changes. Selection and highlighting remain
  available; saved, exported and printed PDFs retain their original margins.
- **Unified, tinted toolbar and tabs.** Both share one continuous background in
  light and dark mode. View ▸ Appearance groups the window and page controls.
  Toolbar Tint offers Sea Glass, Blue, Lavender, Rose, Sand and Graphite.
  Toolbar & Tabs Opacity makes the background translucent while keeping
  controls and labels legible. Document Opacity independently fades the
  document area from 100% down to 30%;
  ⌥⌘↑ / ⌥⌘↓ step it. Blur Behind Window softens whatever shows through either
  area; turn it off for a sharp backdrop. The Blur Strength slider runs from
  Off at 0% to Strong at 100%, independently of opacity; the upper half ramps
  up more quickly to obscure larger background text and shapes. Turning blur off
  remembers its strength. macOS 26 and later use the interior of a clear-glass
  backdrop, with its refractive edges outside the visible area and the tint
  and document opacity controlled separately; earlier
  systems use the standard macOS frosted material.
- **Opens Markdown too.** A `.md` file is typeset into real pages and shown
  through the same reader, so tabs, dark mode, find, paging, and position memory
  all work on it. It re-renders within about half a second whenever the file
  changes on disk, keeping your place. The title bar shows its word count.
  Export the rendered pages with ⇧⌘E — always paginated, however
  you are reading it. Everything Markdown-specific lives in its own **Markdown**
  menu, between View and Go.
- **Markdown previews in Finder.** Select a Markdown file and press Space to
  see Glassine's Manuscript typography, tables, code, task lists, heading links
  and footnotes. The bundled Quick Look extension follows the system's light
  or dark appearance. A document with two or more headings gets a column of
  heading links on the left. See the setup instructions below.
- **Footnotes and heading links.** `[^label]` references and their
  `[^label]: …` definitions are set as superscript markers and a notes section
  at the end, numbered by first use; clicking a marker jumps to the note and
  the note's ↩ jumps back. Headings get GitHub-style anchors, so a
  hand-written table of contents (`[Background](#background)`) is live in the
  rendered pages too.
- **Markdown styles.** Markdown ▸ Style offers six print-quality
  stylesheets — Manuscript (New York serif), Modern (SF, airy), GitHub,
  Antique (Baskerville, old-style numerals), Ink (small-caps heads, tight
  leading) and Academic (Times, indented paragraphs) — plus the body size, under
  Markdown ▸ Text Size (⌥⌘= / ⌥⌘− step through it).
  Drop a `.css` file into `~/Library/Application Support/Glassine/Styles`
  (Markdown ▸ Style ▸ Open Styles Folder…) and it joins the menu; it can
  set the stylesheet's variables (`--body-font`, `--line-height`, `--rule`, …)
  or override anything.
- **Pages or continuous.** Markdown ▸ Pages / Continuous: real Letter
  pages, or one uninterrupted column with no page breaks at all. Reading
  continuously, the toolbar's page counter becomes a progress percentage, and
  ⌥⌘G jumps to one. In Pages view and PDF exports, short Markdown tables stay
  together; long tables break between rows and repeat their column headers.
  A row taller than a whole page can still flow across pages rather than lose
  content.
- **One window, native tabs.** Every PDF opens as a tab (⇧⌘[ / ⇧⌘] switch, drag
  tabs out to split). A bold title identifies the selected tab,
  including in background windows. ⌘T and the tab bar's "+" open a start tab: the new tab
  itself shows your recent files, and picking one fills that tab in place.
  ⌘T also opens a usable start tab when only the standalone Recents window is open.
- **Opens to your recent files, not a file dialog.** With nothing on screen
  Glassine shows a Recents window (⇧⌘O any time), and a new tab shows the same
  picker: the last thirty files you read, with where you left off in each, a
  filter field, drag-and-drop, and "Open Other…" for everything else.
- **Zippy.** Renders through PDFKit, the same engine as Preview. Launches cold in
  well under a second.
- **Remembers where you were** in each file.
- **Saved PDF highlights.** Select text and press ⇧⌘H for yellow, or choose
  Edit ▸ Highlight in or a context-menu color button. Right-click a highlight
  to recolor or delete it; Copy and Look Up remain available. View ▸ Highlights
  (⌥⌘5) lists passages and their pages, with color controls and undoable deletion.
  Adding highlights keeps your sidebar layout; deleting a row selects the next one.
  Add a note from the sidebar's Note… button or a highlight's context menu;
  Done saves the comment with the PDF, and Cancel discards the draft. Notes
  support Undo/Redo and appear beneath their passages in the sidebar. Select
  multiple rows with Shift or Command, then Copy (or ⌘C) to copy their quotations,
  notes and page references as Markdown. Export… or File ▸ Export Highlights as
  Markdown… exports every highlight, grouped by page.
  The first time you highlight, Glassine asks whether to save your name with
  new highlights and notes, where anyone you send the PDF to can see it. Until
  you answer, and if you say no, it adds no name. Glassine ▸ Settings… (⌘,)
  changes the choice; highlights already in a file are left as they are.
  Edit ▸ Remove Author Names from Annotations… takes the names off every
  annotation in the open PDF, whoever made it, and keeps the annotations. It
  does not change the document's own author or other properties.
  Changes save automatically after 1.5 seconds without another edit. ⌘S saves
  immediately, and closing or quitting saves pending changes before proceeding.
  A failed save keeps the edits and allows the normal Save / Don't Save / Cancel
  choice on close. Save As… (⇧⌘S) creates a copy of the current PDF; Export as PDF
  includes pending edits. Highlighting is available for unencrypted PDFs that
  allow commenting and have no signature fields; Markdown remains read-only.
- Arrow keys always page: ↑/← previous, ↓/→ next, ⌘↑/⌘↓ first/last.
- **Sidebar with a table of contents.** ⌃⌘S shows it; ⌥⌘2 and ⌥⌘3 switch
  between page thumbnails and the document's chapters. Markdown gets an outline
  too, synthesised from its headings, and the current entry follows you.
  Continuous Markdown shows contents instead of a thumbnail of its entire length;
  documents without headings offer a Search Document button. Switching back to
  Pages restores the preferred paginated sidebar pane.
- **Search-results sidebar.** ⌘F opens a list of matches with page references
  and surrounding text; click a result or use ⌘G / ⇧⌘G to navigate. View ▸
  Search Results (⌥⌘4) returns to the list. Searches over 500 matches keep all
  results in the list and highlight only the selected match on the page.
  The sidebar has its own editable search field, synchronized with toolbar search;
  clicking its magnifying-glass button focuses that field for immediate typing.
  The active match has an amber outline and a brief navigation pulse (unless
  Reduce Motion is enabled). Clearing the search dismisses the results pane.
- Find with a hit counter and green highlights (⌘F,
  ⌘G / ⇧⌘G), go to page (⌥⌘G), zoom (⌘= / ⌘- / ⌘0 fit / ⌘1 actual),
  back/forward (⌘[ / ⌘]), print, export as PDF (⇧⌘E).

## Build

Building requires Xcode 27 or later: the macOS 27 SDK, because the source uses
AppKit API first declared there, behind availability checks. Apple Silicon only
(the build is arm64; a universal binary would need `lipo` in `build.sh`). The
built app runs on macOS 14 or later.

```sh
./build.sh          # builds build/Glassine.app
./build.sh --run    # builds and launches
./build.sh --debug  # debug configuration
./build.sh --preview # builds a separate Glassine Preview.app with updates disabled
```

`--preview` uses a separate preferences domain and Quick Look extension
identifier, and does not claim default document associations. The preview's
extension appears as **Glassine Preview Markdown** in System Settings.
It can be signed and notarized with `./build.sh --preview --notarize`.

Drag `build/Glassine.app` to `/Applications` if you want it in Launchpad. The
first time it is launched from there, Glassine offers to become the app that
opens Markdown and PDF files, with a checkbox for each; it asks only about the
types another app still opens, and only once (Not Now counts as an answer).
Glassine ▸ Make Glassine the Default Reader… brings the offer back, and
Markdown ▸ Open Markdown Files with Glassine by Default does Markdown alone.
macOS has no install step for a dragged-in app, and a handler the user picked
always wins, so Glassine cannot claim these types silently. A copy launched
straight from a quarantined download (App Translocation) and the
`--preview` build never ask.

For Finder previews, install Glassine in `/Applications` and open it once.
In **System Settings ▸ General ▸ Login Items & Extensions ▸ Quick Look**, enable
**Glassine Markdown Preview**. If another Markdown preview extension is already
enabled, such as Marked Quick Look, turn that provider off there when choosing
Glassine. Glassine does not change another provider's setting. Apple describes
these controls in [Login Items & Extensions settings][extension-settings].
On older macOS versions, find Quick Look under the Extensions settings.

The preview uses the built-in Manuscript style at 12 pt, independently of the
reader's style preferences. Files over 2 MiB show an Open in Glassine notice.
A document with two or more headings gets a headings column on the left
whose links jump to each heading; it is hidden when the panel is narrower than
700 points, and, since the preview runs no scripts, it does not highlight the
section you are reading.
Images embedded as `data:` URIs display. Image files next to the document do
not: macOS sandboxes the extension to the Markdown file itself, so a relative
image shows its alt text in Finder, and only the reader inlines it. Remote
images do not load. Scripts, embedded frames and objects, and `<meta>`,
`<link>` and `<base>` tags are removed, as they are in the reader; any other
embedded HTML is shown as text, except line breaks and bare formatting tags
(`<u>`, `<b>`, `<i>`, `<em>`, `<strong>`, `<s>`, `<sup>`, `<sub>`, `<kbd>`,
`<mark>`, `<small>`); HTML comments stay hidden. Links keep only `#heading`,
web and `mailto:` destinations. Math and Mermaid blocks are shown as source.
PDF previews continue to use macOS's built-in provider.

[extension-settings]: https://support.apple.com/guide/mac-help/mtusr003/mac

Dependencies are Sparkle and [swift-markdown][], which is pinned by commit
because its own manifest depends on swift-cmark by branch and SwiftPM will not
accept a version range on top of that.

[swift-markdown]: https://github.com/swiftlang/swift-markdown

## Glassine for iPad and iPhone

The same reader, native, on iOS 18 and later: PDFs and Markdown memos, the page
content itself inverted in dark mode with the three Dark Paper tones, green find
boxes with a hit count, a table of contents, reading-position memory across
launches, a Recents launch screen, and Markdown typeset by WebKit into real PDF
pages in the six built-in styles plus any `.css` you drop into Files ▸ On My
iPad ▸ Glassine ▸ Styles. On iPad it is a split view with Recents, Thumbnails
and Contents panes and hardware-keyboard paging; on iPhone the same panes are a
sheet. It is **in beta on TestFlight**, not yet on the App Store: email
[dse@danepps.com](mailto:dse@danepps.com) for an invite. To build it from
source you need Xcode 26 and `xcodegen` (`brew install xcodegen`), then
`./build-ios.sh --sim "iPad Pro 11-inch (M5)" --run`; `./build-ios.sh --test`
runs the XCUITest suite, and `./build-ios.sh --device` builds for a paired
device. The portable half of the app lives in `Core/` (SwiftPM package
`GlassineCore`) and is shared with the Mac app; the iOS target is an XcodeGen
spec in `iOS/project.yml`, and `iOS/Glassine.xcodeproj` is generated, not
checked in.

## Layout

```
Package.swift                 Swift Package for the Mac app (depends on Core/)
Support/Info.plist            bundle metadata, PDF and Markdown document types
Support/QuickLook/            preview extension metadata and sandbox entitlements
Support/Acknowledgments.txt   licenses of Sparkle, Swift Markdown and swift-cmark, bundled in both apps
Sources/GlassineQuickLook/    Markdown Quick Look provider, embedded by build.sh
Support/Glassine.icon, .icns, Assets.car   app icon sources and compiled variants
build.sh                      assembles build/Glassine.app
release.sh                    cuts a Mac release and updates glassine-appcast.xml
glassine-appcast.xml          Sparkle feed (appcast.xml is Folio's, frozen)
build-ios.sh                  xcodegen + xcodebuild for the simulator or a device
release-ios.sh                archives, exports and uploads an iOS build to TestFlight
Core/                         GlassineCore: the logic both apps share, with its tests
  MarkdownHTML.swift          Markdown -> HTML + headings + the print stylesheet
  MarkdownPreview.swift       the self-contained HTML page Finder's Quick Look shows
  Prefs.swift                 UserDefaults-backed settings, recents and reading positions
  AnnotationAuthor.swift      the author name written, or not, on new highlights
  FileWatcher.swift           vnode watcher behind Markdown auto-refresh
  ReaderPage.swift            PDFPage subclass that draws dark-mode find highlights
  FindController.swift        incremental find; FindHighlighter.swift its boxes
  PageTextSearch.swift        searches one page's text, ligatures taken apart
  OutlineSync.swift           which chapter the reader is in; HeadingLocator.swift the iOS outline
  ReadingPosition.swift, ReadingAnchor.swift, ReadingProgress.swift   where the reader is
  MarkdownDocumentModel.swift, MarkdownReloader.swift, RenderQueue.swift   the Markdown pipeline
  RecentsModel.swift          rows, filter and labels behind the Recents screens
Sources/Glassine/             the Mac app (AppKit)
  main.swift                  NSApplication bootstrap
  AppDelegate.swift           launch behavior, menu actions, Folio migration
  DefaultAppPrompt.swift      first-launch offer to open Markdown and PDF files
  AuthorNameRemoval.swift     removes the author from every annotation in a PDF
  AuthorPrompt.swift          asks once whether to add a name to highlights and notes
  SettingsWindowController.swift  the Settings window: the author name
  MainMenu.swift              menu bar, built in code
  GlassineDocument.swift      NSDocument wrapper around PDFDocument (PDF or Markdown)
  MarkdownRenderer.swift      offscreen WKWebView + NSPrintOperation that typesets HTML into a PDF
  RecentsViewController.swift   the recents picker: list, filter, drop target
  RecentsWindowController.swift the launch window around that picker
  StartTabWindowController.swift a new tab showing the picker until you pick
  ReaderWindowController.swift  window, toolbar, tabs, find, page field
  ReaderViewController.swift  the PDFView and dark-mode handling
  SidebarViewController.swift sidebar: page thumbnails and the outline pane
iOS/                          the iPad and iPhone app (SwiftUI + PDFKit)
  project.yml                 XcodeGen spec; Glassine.xcodeproj is generated
  Sources/                    app, reader, recents, panes, settings, the iOS Markdown renderer
  UITests/                    XCUITest suite
  Support/                    Info.plist, privacy manifest, launch-screen colour, the icon
```

## How the dark-mode inversion works

The PDF view gets two Core Image filters on its layer: `CIColorInvert` followed
by a 180° `CIHueAdjust`. Together they flip luminance while preserving hue, so
white paper becomes black, black text becomes white, and blue links stay blue.
The GPU applies the filters at composite time, so there is no white flash while
tiles render, appearance changes are instant, and printing is untouched. The
thumbnail sidebar gets the same filters. Colors that must look right *after*
the filter (the page gutter, the green find highlights) are chosen pre-filter.

Find highlights in dark mode are drawn by `ReaderPage` (a `PDFPage` subclass)
with a `.screen` blend over each match, which recolors only the glyphs.

## How Markdown viewing works

A Markdown file is parsed with Apple's [swift-markdown][] and formatted to HTML,
then loaded into a `WKWebView` that lives in a window which is never shown. The
web view is printed to a temporary PDF with `NSPrintOperation`, and that
`PDFDocument` is handed to the normal reader. Nothing on screen is ever a web
view; WebKit is only the typesetter, and it is what gives us real page breaks,
selectable text, and clickable link annotations.

Clicking a link, in a PDF or a rendered Markdown file, follows one rule. Web
and mail links open as usual. A link to a PDF or Markdown file opens in
Glassine. A link to any other file is shown in the Finder and never opened, so
a document cannot run a script with one click. Any other kind of address (a
file server, another app's scheme) asks first. The context menu's Open Link
follows the same rule.

Two details matter. The print has to run through
`runModal(for:delegate:didRun:contextInfo:)` with `canSpawnSeparateThread` set:
WebKit computes its page range only on a secondary print thread, and
`NSPrintOperation.run()` never spawns one, which is the usual cause of blank
output. And margins come from `NSPrintInfo`, not from an `@page` rule, because
WebKit subtracts the print info's margins itself and setting both doubles them.

The stylesheet is two layers: a base layer of structure and CSS variables, and
a style layer that sets those variables — a built-in, or a `.css` file from
`~/Library/Application Support/Glassine/Styles` used verbatim. Colours are picked
for how they look *after* the dark-mode inversion filter, which is a luminance
flip performed in linear light: code and table-header panels are near-white so
they come back as dark grays, and the page background must be pure white,
because even a faintly tinted paper comes back as a visible coloured slab.

Continuous layout is the same pipeline with a different page: the loaded
document is measured with `scrollHeight` and printed onto a single page as tall
as its content, with zero margins and the inch of white space supplied by
`body { padding }`. It is still an ordinary `PDFDocument`, so find, the
outline, and position memory need to know nothing about it.

## Icon

Four widely fanned, heavily outlined sheets of glassine, the front one ruled in red, orange, violet and
blue (the Spectrum palette, shared with Dubitante): a near-white tile in light, a graphite one with the rims blooming in dark.
`Support/Glassine.icon` is an Icon Composer package with those two appearances,
compiled by `scripts/make-icon.sh` into `Support/Assets.car` (macOS 26 uses it
via `CFBundleIconName`). The same script renders `Support/Glassine.icns` as the
fallback for macOS 14 and 15, drawing every size at its own resolution rather
than downsampling 1024. `swift scripts/make-doc-icon.swift` builds
`Support/MarkdownDocument.icns`, the Finder document icon for `.md` files: one
sheet of the same family, red-rimmed, with an M↓ over the four rules.
`swift scripts/make-doc-icon.swift --pdf` builds the matching
`Support/PDFDocument.icns`, with a PDF mark. Both are bundled by `build.sh` and
registered in `Support/Info.plist`. At 16 px the marks simplify to M and P;
larger sizes retain the full marks and colored rules.

## History

Renamed from **Folio** at 1.1.0; the bundle identifier changed with it, so the
first launch carries your Folio settings, reading positions and custom Markdown
styles across, and an installed Folio has to be replaced by hand rather than
updated in place.

## License

MIT. See [LICENSE](LICENSE). The licenses of the bundled open-source components
(Sparkle, Swift Markdown and swift-cmark) are in
[Support/Acknowledgments.txt](Support/Acknowledgments.txt), which ships inside
both apps: Help ▸ Acknowledgments on the Mac, Settings ▸ Acknowledgments on
iPad and iPhone.
