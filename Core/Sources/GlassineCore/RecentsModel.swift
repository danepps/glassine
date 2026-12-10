import Foundation

/// One row of the Recents list: an entry from `Prefs.recentDocuments` after the
/// file has been located.
public struct RecentRow: Sendable, Equatable {
    public var url: URL
    /// The entry's stored path, which is how it is removed from the list. Not
    /// necessarily `url.path` -- a bookmark resolve rewrites one and not yet the
    /// other.
    public var key: String
    public var lastOpened: Date
    public var pageCount: Int?
    public var isMissing: Bool

    public init(url: URL, key: String, lastOpened: Date, pageCount: Int?, isMissing: Bool) {
        self.url = url
        self.key = key
        self.lastOpened = lastOpened
        self.pageCount = pageCount
        self.isMissing = isMissing
    }
}

/// The recents list as data: building the rows, filtering them, and the two
/// strings a row shows besides its name. The view (an `NSTableView` on the Mac,
/// a `List` on iOS) owns everything else.
public enum RecentsModel {

    /// `rows()` off the main thread, delivered on it. This is what the views
    /// call: locating an entry asks the file system, and a file on a
    /// disconnected network share or an unmounted drive can keep that waiting
    /// for the OS timeout. The views keep showing the rows they have until these
    /// arrive, so a slow volume leaves the list a moment out of date instead of
    /// hanging the window.
    ///
    /// The work runs on the queue that records opens, so the rows include every
    /// open noted before the call, and completions run in the order the calls
    /// were made.
    public static func rows(completion: @escaping @MainActor @Sendable ([RecentRow]) -> Void) {
        Prefs.performAfterRecentDocumentWrites {
            let resolved = rows()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion(resolved) }
            }
        }
    }

    /// Most recent first, each entry located: a moved file resolves through its
    /// bookmark and reads as itself rather than "Not found". This blocks on the
    /// file system, so a view uses `rows(completion:)` instead.
    ///
    /// One row per key: an older entry whose bookmark leads to a file that has
    /// a newer entry of its own (renamed, then reopened) is dropped, as
    /// `resolvedURL` drops it from the stored list. The views use the key as
    /// the row's identity.
    public static func rows() -> [RecentRow] {
        var seen = Set<String>()
        return Prefs.recentDocuments.compactMap { entry in
            let resolved = Prefs.resolvedURL(for: entry)
            let row = RecentRow(url: resolved ?? entry.url,
                                key: resolved?.path ?? entry.path,
                                lastOpened: entry.lastOpened,
                                pageCount: entry.pageCount,
                                isMissing: resolved == nil)
            return seen.insert(row.key).inserted ? row : nil
        }
    }

    /// Case-insensitive, on the **file name** only -- filtering on the whole
    /// path would match every file in a folder whose name happens to contain
    /// the query. An empty (or all-whitespace) query keeps everything.
    public static func filter(_ rows: [RecentRow], query: String) -> [RecentRow] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return rows }
        return rows.filter { $0.url.lastPathComponent.localizedCaseInsensitiveContains(trimmed) }
    }

    /// The containing folder, plus how far in the reader got if there is a
    /// saved position. A Markdown file has no page count until it is typeset,
    /// so it shows just the page it was left on.
    public static func detailText(_ row: RecentRow,
                                  home: String = NSHomeDirectory()) -> String {
        var folder = row.url.deletingLastPathComponent().path
        // Only a leading home path: "/Volumes/Backup/Users/dan/x" is not "~/x".
        if folder == home {
            folder = "~"
        } else if folder.hasPrefix(home + "/") {
            folder = "~" + folder.dropFirst(home.count)
        }
        guard let position = Prefs.lastPosition(for: row.url) else { return folder }
        let page = position.pageIndex + 1
        if let count = row.pageCount, count > 0 {
            return "\(folder)  ·  p. \(page) of \(count)"
        }
        return "\(folder)  ·  p. \(page)"
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("d MMM")
        return formatter
    }()

    private static let olderFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("d MMM y")
        return formatter
    }()

    public static func dateText(_ date: Date, now: Date = Date()) -> String {
        // A seeded entry can have no date at all: better blank than 1 Jan 2001.
        guard date > .distantPast else { return "" }
        let calendar = Calendar.current
        // Against `now` rather than the system clock, so the caller (and a
        // test) decides what today is.
        if calendar.isDate(date, inSameDayAs: now) {
            return "Today, " + timeFormatter.string(from: date)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return dayFormatter.string(from: date)
        }
        return olderFormatter.string(from: date)
    }
}
