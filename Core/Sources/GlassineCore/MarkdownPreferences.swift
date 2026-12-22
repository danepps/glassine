import Foundation
import GlassineMarkdown

// The preference-backed half of the Markdown styling API. GlassineMarkdown
// itself reads no preferences, so that it builds where `Prefs` cannot.

extension MarkdownStyle {
    /// Where custom stylesheets live. `~/Library/Application Support/Glassine/Styles`
    /// on the Mac; whatever `Prefs.stylesDirectory` is set to elsewhere.
    public static var folder: URL { Prefs.stylesDirectory }

    /// The `.css` files in that folder, in name order. Read every time the Style
    /// menu opens, so a newly dropped file needs no relaunch.
    public static func customStyles() -> [MarkdownStyle] {
        customStyles(in: folder)
    }

    public static func css(forID id: String) -> String {
        css(forID: id, in: folder)
    }
}

extension MarkdownStyling {
    /// Resolved from `Prefs` on the main thread (a custom style's CSS is read
    /// from disk here) and then carried around as a value, so the HTML itself
    /// can be built off-main.
    public static var current: MarkdownStyling {
        let id = Prefs.markdownStyle
        return MarkdownStyling(styleID: id,
                               css: MarkdownStyle.css(forID: id),
                               size: Prefs.markdownFontSize,
                               layout: Prefs.markdownLayout)
    }
}
