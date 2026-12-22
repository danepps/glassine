import Foundation
import Testing
@testable import GlassineCore

/// Every test here swaps `Prefs.defaults` for an isolated suite, so they run one
/// at a time and put `.standard` back afterwards. Nothing in this file may touch
/// the real preferences domain.
@Suite("Prefs", .serialized)
struct PrefsTests {

    /// Run `body` against a private defaults suite.
    private func withIsolatedDefaults(_ body: () throws -> Void) rethrows {
        let name = "com.epps.Glassine.tests.\(UUID().uuidString)"
        guard let suite = UserDefaults(suiteName: name) else {
            Issue.record("could not make a defaults suite")
            return
        }
        let previous = Prefs.defaults
        Prefs.defaults = suite
        defer {
            Prefs.flushRecentDocumentWrites()
            Prefs.defaults = previous
            suite.removePersistentDomain(forName: name)
        }
        try body()
    }

    @Test("The author name starts unasked, and no name is a stored answer")
    func annotationAuthor() {
        withIsolatedDefaults {
            #expect(Prefs.annotationAuthor == .notAsked)
            Prefs.annotationAuthor = .name("Sample Reader")
            #expect(Prefs.annotationAuthor == .name("Sample Reader"))
            Prefs.annotationAuthor = .noName
            #expect(Prefs.annotationAuthor == .noName)
            Prefs.annotationAuthor = .notAsked
            #expect(Prefs.annotationAuthor == .notAsked)
            #expect(Prefs.defaults.object(forKey: "annotationAuthor") == nil)
        }
    }

    @Test("Every key round trips, and the defaults are what they always were")
    func roundTrips() {
        withIsolatedDefaults {
            // Defaults first: an empty domain must read as the shipped defaults.
            #expect(Prefs.invertInDarkMode == true)
            #expect(Prefs.keepImageColors == true)
            #expect(Prefs.darkPaper == .black)
            #expect(Prefs.appearance == .system)
            #expect(Prefs.sidebarMode == .thumbnails)
            #expect(Prefs.windowOpacity == 1.0)
            #expect(Prefs.windowBlur == true)
            #expect(Prefs.markdownStyle == MarkdownStyle.defaultID)
            #expect(Prefs.markdownLayout == .pages)
            #expect(Prefs.markdownFontSize == 11)
            #expect(Prefs.recentDocuments.isEmpty)
            #expect(Prefs.lastPosition(for: URL(fileURLWithPath: "/tmp/x.pdf")) == nil)

            Prefs.invertInDarkMode = false
            #expect(Prefs.invertInDarkMode == false)

            Prefs.keepImageColors = false
            #expect(Prefs.keepImageColors == false)
            #expect(Prefs.invertInDarkMode == false, "independent of the invert switch")

            Prefs.darkPaper = .gray
            #expect(Prefs.darkPaper == .gray)

            Prefs.appearance = .dark
            #expect(Prefs.appearance == .dark)

            Prefs.sidebarMode = .outline
            #expect(Prefs.sidebarMode == .outline)

            Prefs.windowOpacity = 0.55
            #expect(Prefs.windowOpacity == 0.55)
            // Clamped to the range and rounded to two decimals.
            Prefs.windowOpacity = 0.01
            #expect(Prefs.windowOpacity == Prefs.minWindowOpacity)
            Prefs.windowOpacity = 5
            #expect(Prefs.windowOpacity == Prefs.maxWindowOpacity)
            Prefs.windowOpacity = 0.8999999999
            #expect(Prefs.windowOpacity == 0.9)

            Prefs.windowBlur = false
            #expect(Prefs.windowBlur == false)

            Prefs.markdownStyle = "custom:Mine"
            #expect(Prefs.markdownStyle == "custom:Mine")

            Prefs.markdownLayout = .continuous
            #expect(Prefs.markdownLayout == .continuous)

            Prefs.markdownFontSize = 13
            #expect(Prefs.markdownFontSize == 13)
            // A size that is not on the menu is refused, not stored.
            Prefs.markdownFontSize = 42
            #expect(Prefs.markdownFontSize == 13)

            let file = URL(fileURLWithPath: "/tmp/glassine-test.pdf")
            Prefs.setLastPosition(Prefs.Position(pageIndex: 7, x: 12, y: 340), for: file)
            let read = Prefs.lastPosition(for: file)
            #expect(read?.pageIndex == 7)
            #expect(read?.x == 12)
            #expect(read?.y == 340)
            #expect(Prefs.lastAccess(for: file) != nil)
        }
    }

    @Test("A pre-4.0 three-element position entry still reads")
    func legacyPositionEntry() {
        withIsolatedDefaults {
            let file = URL(fileURLWithPath: "/tmp/legacy.pdf")
            Prefs.defaults.set([file.path: [3.0, 1.0, 2.0]], forKey: "lastPositions")
            #expect(Prefs.lastPosition(for: file)?.pageIndex == 3)
            // No stamp: treated as least recently used, and no date to report.
            #expect(Prefs.lastAccess(for: file) == nil)
        }
    }

    @Test("Invalid saved positions are rejected without losing valid entries")
    func invalidPositionEntries() {
        withIsolatedDefaults {
            let invalid = URL(fileURLWithPath: "/tmp/invalid.pdf")
            let legacy = URL(fileURLWithPath: "/tmp/legacy.pdf")
            let current = URL(fileURLWithPath: "/tmp/current.pdf")
            let badEntries: [[Double]] = [
                [], [0], [0, 1],
                [1e30, 0, 0], [Double(Int.max), 0, 0],
                [.nan, 0, 0], [.infinity, 0, 0], [-.infinity, 0, 0],
                [-1, 0, 0], [1.5, 0, 0],
                [0, .nan, 0], [0, .infinity, 0], [0, -.infinity, 0],
                [0, 0, .nan], [0, 0, .infinity], [0, 0, -.infinity]
            ]
            for raw in badEntries {
                Prefs.defaults.set([
                    invalid.path: raw,
                    legacy.path: [0, -12, 34],
                    current.path: [7, 12, 340, 123]
                ], forKey: "lastPositions")
                #expect(Prefs.lastPosition(for: invalid) == nil)
                #expect(Prefs.lastPosition(for: legacy) == Prefs.Position(pageIndex: 0, x: -12, y: 34))
                #expect(Prefs.lastPosition(for: current) == Prefs.Position(pageIndex: 7, x: 12, y: 340))
            }
        }
    }

    @Test("Interface opacity persists independently of existing document settings")
    func interfaceOpacity() {
        withIsolatedDefaults {
            // Upgrading retains the user's document opacity, and the new
            // control starts opaque until explicitly adjusted.
            Prefs.defaults.set(0.55, forKey: "windowOpacity")
            #expect(Prefs.interfaceOpacity == 1)
            Prefs.interfaceOpacity = 0.719
            #expect(Prefs.interfaceOpacity == 0.72)
            #expect(Prefs.defaults.double(forKey: "interfaceOpacity") == 0.72)
            #expect(Prefs.windowOpacity == 0.55)
            Prefs.windowOpacity = 1
            #expect(Prefs.interfaceOpacity == 0.72)
            #expect(Prefs.hasWindowTransparency)
            Prefs.interfaceOpacity = 1
            #expect(!Prefs.hasWindowTransparency)
            Prefs.windowOpacity = 0.55
            #expect(Prefs.hasWindowTransparency)

            for (requested, expected) in [(0.1, 0.3), (2.0, 1.0), (0.889, 0.89),
                                           (Double.nan, 1.0), (Double.infinity, 1.0)] {
                Prefs.interfaceOpacity = requested
                #expect(Prefs.interfaceOpacity == expected)
                Prefs.defaults.set(requested, forKey: "interfaceOpacity")
                #expect(Prefs.interfaceOpacity == expected)
            }
            Prefs.defaults.set("invalid", forKey: "interfaceOpacity")
            #expect(Prefs.interfaceOpacity == 1)
        }
    }

    @Test("Blur strength and toolbar tint preserve independent appearance settings")
    func blurAndTintPreferences() {
        withIsolatedDefaults {
            #expect(Prefs.windowBlurStrength == 0.5)
            #expect(Prefs.toolbarTint == .seaGlass)
            Prefs.windowOpacity = 0.45
            Prefs.interfaceOpacity = 0.3
            Prefs.windowBlurStrength = 0.76
            Prefs.toolbarTint = .rose
            #expect(Prefs.defaults.double(forKey: "windowBlurStrength") == 0.76)
            #expect(Prefs.toolbarTint == .rose)
            Prefs.windowBlur = false
            #expect(Prefs.windowBlurStrength == 0.76)
            #expect(Prefs.windowOpacity == 0.45 && Prefs.interfaceOpacity == 0.3)

            for (input, expected) in [(0.0, 0.0), (-1.0, 0.0), (5.0, 1.0),
                                      (0.456, 0.46), (Double.nan, 0.5), (Double.infinity, 0.5)] {
                Prefs.windowBlurStrength = input
                #expect(Prefs.windowBlurStrength == expected)
                Prefs.defaults.set(input, forKey: "windowBlurStrength")
                #expect(Prefs.windowBlurStrength == expected)
            }
            Prefs.defaults.set("invalid", forKey: "windowBlurStrength")
            Prefs.defaults.set(999, forKey: "toolbarTint")
            #expect(Prefs.windowBlurStrength == 0.5)
            #expect(Prefs.toolbarTint == .seaGlass)
        }
    }

    @Test("The 501st position evicts the least recently used entry")
    func positionLRUEviction() {
        withIsolatedDefaults {
            // 500 entries with distinguishable access stamps, oldest first.
            var table: [String: Any] = [:]
            for index in 0..<500 {
                table["/tmp/file-\(index).pdf"] = [Double(index), 0.0, 0.0, Double(index)]
            }
            Prefs.defaults.set(table, forKey: "lastPositions")

            let fresh = URL(fileURLWithPath: "/tmp/file-new.pdf")
            Prefs.setLastPosition(Prefs.Position(pageIndex: 1, x: 0, y: 0), for: fresh)

            let after = Prefs.defaults.dictionary(forKey: "lastPositions") ?? [:]
            #expect(after.count == 500)
            #expect(after["/tmp/file-0.pdf"] == nil)      // stamp 0: the oldest
            #expect(after["/tmp/file-1.pdf"] != nil)
            #expect(after["/tmp/file-499.pdf"] != nil)
            #expect(after["/tmp/file-new.pdf"] != nil)
        }
    }

    @Test("The recents list is capped at 30 and keeps its fields")
    func recentDocumentsCap() {
        withIsolatedDefaults {
            let now = Date()
            var seeded: [RecentDocument] = []
            for index in 0..<35 {
                let bookmark: Data? = index == 0 ? Data([1, 2, 3]) : nil
                let pages: Int? = index == 0 ? 211 : nil
                let when: Date = now.addingTimeInterval(-Double(index))
                seeded.append(RecentDocument(path: "/tmp/doc-\(index).pdf",
                                             bookmark: bookmark,
                                             lastOpened: when,
                                             pageCount: pages))
            }
            Prefs.recentDocuments = seeded
            let stored = Prefs.recentDocuments
            #expect(stored.count == Prefs.maxRecentDocuments)
            #expect(stored.first?.path == "/tmp/doc-0.pdf")
            #expect(stored.first?.pageCount == 211)
            #expect(stored.first?.bookmark == Data([1, 2, 3]))
            #expect(stored.last?.path == "/tmp/doc-29.pdf")
            #expect(stored[1].pageCount == nil)
            #expect(stored[1].bookmark == nil)
        }
    }

    @Test("Noting a document de-duplicates it and moves it to the front")
    func recentDocumentsDeduplication() {
        withIsolatedDefaults {
            let directory = TempDirectory()
            let first = directory.write(Data("a".utf8), to: "first.pdf")
            let second = directory.write(Data("b".utf8), to: "second.pdf")

            Prefs.noteRecentDocument(first, pageCount: 3)
            Prefs.noteRecentDocument(second, pageCount: 4)
            Prefs.noteRecentDocument(first, pageCount: 9)
            Prefs.flushRecentDocumentWrites()

            let rows = Prefs.recentDocuments
            #expect(rows.count == 2)
            #expect(rows.first?.path == first.standardizedFileURL.path)
            #expect(rows.first?.pageCount == 9)
            #expect(rows.last?.path == second.standardizedFileURL.path)
            // A real open earns a bookmark; a seeded entry would not have one.
            #expect(rows.first?.bookmark != nil)
        }
    }

    @Test("Removing a recent document drops exactly that path")
    func removeRecentDocument() {
        withIsolatedDefaults {
            Prefs.recentDocuments = (0..<3).map {
                RecentDocument(path: "/tmp/r-\($0).pdf", bookmark: nil,
                               lastOpened: Date(), pageCount: nil)
            }
            Prefs.removeRecentDocument(path: "/tmp/r-1.pdf")
            Prefs.flushRecentDocumentWrites()
            #expect(Prefs.recentDocuments.map(\.path) == ["/tmp/r-0.pdf", "/tmp/r-2.pdf"])
        }
    }

    /// Hold the queue before bookmark creation so the test controls the order
    /// of requests independently of how quickly the file system answers.
    private func withRecentWritesPaused(_ body: () -> Void) throws {
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        Prefs.performAfterRecentDocumentWrites {
            entered.signal()
            _ = resume.wait(timeout: .now() + 5)
        }
        defer { resume.signal() }
        try #require(entered.wait(timeout: .now() + 5) == .success)
        body()
    }

    @Test("A queued open cannot undo a later removal of that same file")
    func queuedOpenThenRemoval() throws {
        try withIsolatedDefaults {
            let directory = TempDirectory()
            let file = directory.write(Data("old".utf8), to: "old.pdf")
            let kept = directory.write(Data("kept".utf8), to: "kept.pdf")
            Prefs.recentDocuments = [file, kept].map {
                RecentDocument(path: $0.standardizedFileURL.path, bookmark: nil,
                               lastOpened: Date(), pageCount: 1)
            }

            try withRecentWritesPaused {
                Prefs.noteRecentDocument(file, pageCount: 7)
                Prefs.removeRecentDocument(path: file.standardizedFileURL.path)
            }
            Prefs.flushRecentDocumentWrites()
            #expect(Prefs.recentDocuments.map(\.path) == [kept.standardizedFileURL.path])
        }
    }

    @Test("Moving a file after a queued open leaves only its new Recents path")
    func queuedOpenThenMove() throws {
        try withIsolatedDefaults {
            let directory = TempDirectory()
            let old = directory.write(Data("old".utf8), to: "old.pdf")
            let moved = directory.url.appendingPathComponent("moved.pdf")
            Prefs.recentDocuments = [
                RecentDocument(path: old.standardizedFileURL.path, bookmark: nil,
                               lastOpened: Date(), pageCount: 1)
            ]
            try FileManager.default.moveItem(at: old, to: moved)

            try withRecentWritesPaused {
                Prefs.noteRecentDocument(old, pageCount: 1)
                Prefs.removeRecentDocument(path: old.standardizedFileURL.path)
                Prefs.noteRecentDocument(moved, pageCount: 7)
            }
            Prefs.flushRecentDocumentWrites()
            #expect(Prefs.recentDocuments.map(\.path) == [moved.standardizedFileURL.path])
            #expect(Prefs.recentDocuments.first?.pageCount == 7)
            #expect(Prefs.recentDocuments.first?.bookmark != nil)
        }
    }

    /// Pause an open after its list read, then attempt a second mutation. An
    /// unprotected writer would publish the stale snapshot after that mutation;
    /// a protected writer makes the second mutation wait for its transaction.
    private func overlappingRecentUpdate(
        initial: [RecentDocument], opening url: URL,
        mutation: @escaping @Sendable () -> Void
    ) throws -> [RecentDocument] {
        Prefs.flushRecentDocumentWrites()
        let name = "com.epps.Glassine.tests.\(UUID())"
        let suite = try #require(HeldRecentReadDefaults(suiteName: name))
        let previous = Prefs.defaults
        Prefs.defaults = suite
        let finished = DispatchGroup()
        defer {
            suite.releaseRead.signal()
            finished.wait()
            Prefs.flushRecentDocumentWrites()
            Prefs.defaults = previous
            suite.removePersistentDomain(forName: name)
        }
        Prefs.recentDocuments = initial
        suite.arm()
        Prefs.noteRecentDocument(url, pageCount: 7)
        try #require(suite.capturedRead.wait(timeout: .now() + 5) == .success)
        finished.enter()
        DispatchQueue.global().async {
            mutation()
            finished.leave()
        }
        // Give an unprotected mutation time to finish before the stale open
        // writes. With the lock it cannot finish until releaseRead is signaled.
        _ = finished.wait(timeout: .now() + 0.2)
        suite.releaseRead.signal()
        try #require(finished.wait(timeout: .now() + 5) == .success)
        Prefs.flushRecentDocumentWrites()
        return Prefs.recentDocuments
    }

    @Test("An overlapping open cannot resurrect a removed recent file")
    func concurrentRecentRemoval() throws {
        let directory = TempDirectory()
        let old = directory.write(Data("old".utf8), to: "old.pdf")
        let new = directory.write(Data("new".utf8), to: "new.pdf")
        let entries = try overlappingRecentUpdate(initial: [
            RecentDocument(path: old.path, bookmark: nil, lastOpened: Date(), pageCount: 1)
        ], opening: new) {
            Prefs.removeRecentDocument(path: old.path)
        }
        #expect(entries.map(\.path) == [new.standardizedFileURL.path])
        #expect(entries.first?.pageCount == 7)
    }

    @Test("An overlapping open and bookmark relocation both survive")
    func concurrentRecentRelocation() throws {
        let directory = TempDirectory()
        let old = directory.write(Data("old".utf8), to: "before.pdf")
        let entry = RecentDocument(path: old.path, bookmark: try old.bookmarkData(),
                                   lastOpened: Date(), pageCount: 3)
        let moved = directory.url.appendingPathComponent("after.pdf")
        try FileManager.default.moveItem(at: old, to: moved)
        let new = directory.write(Data("new".utf8), to: "new.pdf")
        let entries = try overlappingRecentUpdate(initial: [entry], opening: new) {
            _ = Prefs.resolvedURL(for: entry)
        }
        #expect(entries.map(\.path) == [new.standardizedFileURL.path, moved.standardizedFileURL.path])
        #expect(entries.map(\.pageCount) == [7, 3])
    }

    @Test("Seeding cannot overwrite a document opened while legacy entries were collected")
    func seedAfterConcurrentOpen() throws {
        let directory = TempDirectory()
        let new = directory.write(Data("new".utf8), to: "new.pdf")
        let legacy = RecentDocument(path: "/tmp/legacy.pdf", bookmark: nil,
                                    lastOpened: .distantPast, pageCount: nil)
        let entries = try overlappingRecentUpdate(initial: [], opening: new) {
            Prefs.seedRecentDocuments([legacy])
        }
        #expect(entries.map(\.path) == [new.standardizedFileURL.path])
    }

    @Test("resolvedURL finds a moved file through its bookmark and rewrites the entry")
    func resolvedURLFollowsAMove() throws {
        try withIsolatedDefaults {
            let directory = TempDirectory()
            let original = directory.write(Data("pdf".utf8), to: "before.pdf")
            let bookmark = try original.bookmarkData()

            let moved = directory.url.appendingPathComponent("after.pdf")
            try FileManager.default.moveItem(at: original, to: moved)

            let entry = RecentDocument(path: original.path, bookmark: bookmark,
                                       lastOpened: Date(), pageCount: nil)
            Prefs.recentDocuments = [entry]

            let resolved = Prefs.resolvedURL(for: entry)
            #expect(resolved?.lastPathComponent == "after.pdf")
            // The stored entry now names the new location.
            #expect(Prefs.recentDocuments.first?.path == moved.standardizedFileURL.path)

            // A file that is really gone resolves to nothing.
            try FileManager.default.removeItem(at: moved)
            #expect(Prefs.resolvedURL(for: RecentDocument(path: moved.path, bookmark: bookmark,
                                                          lastOpened: Date(),
                                                          pageCount: nil)) == nil)
        }
    }

    @Test("A renamed file that is reopened leaves one Recents entry and one row")
    func renamedAndReopened() throws {
        try withIsolatedDefaults {
            let directory = TempDirectory()
            let original = directory.write(Data("pdf".utf8), to: "draft.pdf")
            Prefs.noteRecentDocument(original, pageCount: 2)
            Prefs.flushRecentDocumentWrites()

            let renamed = directory.url.appendingPathComponent("final.pdf")
            try FileManager.default.moveItem(at: original, to: renamed)
            Prefs.noteRecentDocument(renamed, pageCount: 5)
            Prefs.flushRecentDocumentWrites()
            let path = renamed.standardizedFileURL.path

            // The old entry's bookmark leads to the reopened file: one row, the
            // newer entry's.
            let rows = RecentsModel.rows()
            #expect(rows.map(\.key) == [path])
            #expect(rows.first?.pageCount == 5)
            #expect(Prefs.recentDocuments.map(\.path) == [path])
            #expect(RecentsModel.rows().map(\.key) == [path])
        }
    }

    @Test("A file moved over an older entry's path keeps the more recent entry")
    func movedOverOlderEntry() throws {
        try withIsolatedDefaults {
            let directory = TempDirectory()
            let older = directory.write(Data("old".utf8), to: "report.pdf")
            Prefs.noteRecentDocument(older, pageCount: 3)
            let newer = directory.write(Data("new".utf8), to: "report-v2.pdf")
            Prefs.noteRecentDocument(newer, pageCount: 8)
            Prefs.flushRecentDocumentWrites()

            // The newer file replaces the older one under the older name.
            try FileManager.default.removeItem(at: older)
            try FileManager.default.moveItem(at: newer, to: older)
            let path = older.standardizedFileURL.path

            let rows = RecentsModel.rows()
            #expect(rows.map(\.key) == [path])
            #expect(rows.first?.pageCount == 8)
            #expect(Prefs.recentDocuments.map(\.path) == [path])
            #expect(Prefs.recentDocuments.first?.pageCount == 8)
        }
    }

    @Test("A damaged element in the stored recents list loses only itself")
    func damagedRecentElement() {
        withIsolatedDefaults {
            Prefs.defaults.set([["path": "/tmp/first.pdf", "date": 1.0],
                                "not a dictionary",
                                ["no path": true],
                                ["path": "/tmp/second.pdf", "date": 2.0]],
                               forKey: "recentDocuments")
            #expect(Prefs.recentDocuments.map(\.path) == ["/tmp/first.pdf", "/tmp/second.pdf"])
        }
    }

    @Test("The appearance override hook fires from the setter, in order")
    func appearanceHook() {
        withIsolatedDefaults {
            var seen: [AppearanceMode] = []
            var storedWhenCalled: [Int] = []
            Prefs.applyAppearanceOverride = { mode in
                seen.append(mode)
                storedWhenCalled.append(Prefs.defaults.integer(forKey: "appearance"))
            }
            defer { Prefs.applyAppearanceOverride = nil }

            Prefs.appearance = .light
            Prefs.appearance = .dark
            #expect(seen == [.light, .dark])
            // The value is written before the hook runs, as it always was.
            #expect(storedWhenCalled == [1, 2])
        }
    }

    @Test("The styles directory is injectable and drives the custom style list")
    func stylesDirectory() {
        let directory = TempDirectory()
        let previous = Prefs.stylesDirectory
        Prefs.stylesDirectory = directory.url
        defer { Prefs.stylesDirectory = previous }

        directory.write(Data("body { color: red }".utf8), to: "Zebra.css")
        directory.write(Data("body { color: blue }".utf8), to: "Apple.css")
        directory.write(Data("not css".utf8), to: "notes.txt")

        let styles = MarkdownStyle.customStyles()
        #expect(styles.map(\.title) == ["Apple", "Zebra"])
        #expect(styles.map(\.id) == ["custom:Apple", "custom:Zebra"])
        #expect(MarkdownStyle.css(forID: "custom:Zebra") == "body { color: red }")
        // A custom style whose file has gone falls back to the default built-in.
        #expect(MarkdownStyle.css(forID: "custom:Missing")
                == MarkdownHTML.builtInStyle(MarkdownStyle.defaultID))
        #expect(MarkdownStyle.folder == directory.url)

        withIsolatedDefaults {
            Prefs.markdownStyle = "custom:Zebra"
            Prefs.markdownFontSize = 14
            Prefs.markdownLayout = .continuous
            let expected = MarkdownStyling(styleID: "custom:Zebra", css: "body { color: red }",
                                           size: 14, layout: .continuous)
            #expect(MarkdownStyling.current == expected)
        }
    }

    @Test("RecentsModel.detailText reports the folder and the saved page")
    func detailText() {
        withIsolatedDefaults {
            let home = "/Users/tester"
            let url = URL(fileURLWithPath: home + "/Papers/memo.pdf")

            let plain = RecentRow(url: url, key: url.path, lastOpened: Date(),
                                  pageCount: nil, isMissing: false)
            #expect(RecentsModel.detailText(plain, home: home) == "~/Papers")

            Prefs.setLastPosition(Prefs.Position(pageIndex: 11, x: 0, y: 0), for: url)
            #expect(RecentsModel.detailText(plain, home: home) == "~/Papers  ·  p. 12")

            let counted = RecentRow(url: url, key: url.path, lastOpened: Date(),
                                    pageCount: 30, isMissing: false)
            #expect(RecentsModel.detailText(counted, home: home) == "~/Papers  ·  p. 12 of 30")
        }
    }

    @Test("RecentsModel.rows marks a file that is not there")
    func rowsMarkMissingFiles() {
        withIsolatedDefaults {
            let directory = TempDirectory()
            let real = directory.write(Data("x".utf8), to: "real.pdf")
            Prefs.recentDocuments = [
                RecentDocument(path: real.path, bookmark: nil,
                               lastOpened: Date(), pageCount: 5),
                RecentDocument(path: directory.url.appendingPathComponent("gone.pdf").path,
                               bookmark: nil, lastOpened: Date(), pageCount: nil)
            ]
            let rows = RecentsModel.rows()
            #expect(rows.count == 2)
            #expect(rows[0].isMissing == false)
            #expect(rows[0].pageCount == 5)
            #expect(rows[1].isMissing == true)
        }
    }

    @Test("RecentsModel.rows(completion:) waits for queued opens and calls back on the main thread")
    func asynchronousRowsFollowQueuedOpens() async {
        let name = "com.epps.Glassine.tests.\(UUID().uuidString)"
        guard let suite = UserDefaults(suiteName: name) else {
            Issue.record("could not make a defaults suite")
            return
        }
        let previous = Prefs.defaults
        Prefs.defaults = suite
        defer {
            Prefs.flushRecentDocumentWrites()
            Prefs.defaults = previous
            suite.removePersistentDomain(forName: name)
        }

        let directory = TempDirectory()
        let file = directory.write(Data("x".utf8), to: "opened.pdf")
        // Not flushed: the rows have to come from behind this write on their own.
        Prefs.noteRecentDocument(file, pageCount: 4)
        let rows = await withCheckedContinuation { continuation in
            RecentsModel.rows { rows in
                #expect(Thread.isMainThread)
                continuation.resume(returning: rows)
            }
        }
        #expect(rows.map(\.key) == [file.standardizedFileURL.path])
        #expect(rows.first?.pageCount == 4)
        #expect(rows.first?.isMissing == false)
    }
}

private final class HeldRecentReadDefaults: UserDefaults, @unchecked Sendable {
    let capturedRead = DispatchSemaphore(value: 0)
    let releaseRead = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var holdNextRead = false

    func arm() { lock.withLock { holdNextRead = true } }

    override func array(forKey key: String) -> [Any]? {
        let snapshot = super.array(forKey: key)
        let shouldHold = lock.withLock {
            guard holdNextRead, key == "recentDocuments" else { return false }
            holdNextRead = false
            return true
        }
        if shouldHold {
            capturedRead.signal()
            _ = releaseRead.wait(timeout: .now() + 10)
        }
        return snapshot
    }
}
