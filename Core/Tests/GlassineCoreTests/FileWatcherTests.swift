import Foundation
import Testing
@testable import GlassineCore

@MainActor
@Suite("FileWatcher", .serialized)
struct FileWatcherTests {

    private final class Counter { var count = 0 }

    private func withFile(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlassineWatcher-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("watched.pdf")
        try Data("first".utf8).write(to: url)
        try await body(url)
    }

    private func waitUntil(seconds: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(condition())
    }

    @Test("A write by someone else is reported once")
    func reportsOutsideWrite() async throws {
        try await withFile { url in
            let counter = Counter()
            let watcher = FileWatcher(url: url) { counter.count += 1 }
            defer { watcher.stop() }
            try await Task.sleep(for: .milliseconds(100))
            try Data("second, and longer".utf8).write(to: url, options: .atomic)
            try await waitUntil { counter.count == 1 }
            try await Task.sleep(for: .milliseconds(500))
            #expect(counter.count == 1)
        }
    }

    @Test("An atomic save between the owner's read and watcher setup is reported once")
    func readBeforeWatch() async throws {
        try await withFile { url in
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            let read = try #require(FileWatcher.Signature(url: url))
            try Data("other".utf8).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            let replaced = try #require(FileWatcher.Signature(url: url))
            #expect(replaced != read)
            #expect(!replaced.matchesCrossVolumeMove(from: read))

            let counter = Counter()
            let watcher = FileWatcher(url: url, baseline: read) { counter.count += 1 }
            defer { watcher.stop() }
            try await waitUntil { counter.count == 1 }
            watcher.poke()
            try await Task.sleep(for: .milliseconds(500))
            #expect(counter.count == 1)
        }
    }

    @Test("A write the owner claims with acceptCurrentState is not reported")
    func ownWriteIsSwallowed() async throws {
        try await withFile { url in
            let counter = Counter()
            let watcher = FileWatcher(url: url) { counter.count += 1 }
            defer { watcher.stop() }
            try await Task.sleep(for: .milliseconds(100))
            try Data("saved by the owner".utf8).write(to: url, options: .atomic)
            watcher.acceptCurrentState()
            try await Task.sleep(for: .milliseconds(600))
            #expect(counter.count == 0)

            // ...and the next outside write is still seen.
            try Data("then someone else".utf8).write(to: url, options: .atomic)
            try await waitUntil { counter.count == 1 }
        }
    }

    @Test("A change already on its way to the main actor is dropped once claimed")
    func inFlightChangeIsDropped() async throws {
        try await withFile { url in
            let counter = Counter()
            let watcher = FileWatcher(url: url) { counter.count += 1 }
            defer { watcher.stop() }
            try Data("saved by the owner".utf8).write(to: url, options: .atomic)
            watcher.poke()
            // Hold the main actor past the debounce, so the watcher has seen the
            // change and queued its delivery before the owner claims the write.
            Thread.sleep(forTimeInterval: 0.5)
            watcher.acceptCurrentState()
            try await Task.sleep(for: .milliseconds(400))
            #expect(counter.count == 0)
        }
    }

    @Test("Retargeting drops an old-file delivery and watches the new baseline")
    func retargetDropsOldChanges() async throws {
        try await withFile { url in
            let destination = url.deletingLastPathComponent().appendingPathComponent("copy.pdf")
            try Data("copy".utf8).write(to: destination)
            let counter = Counter()
            let watcher = FileWatcher(url: url) { counter.count += 1 }
            defer { watcher.stop() }
            #expect(watcher.acceptCurrentState(at: destination) == nil)
            try Data("old file changed".utf8).write(to: url, options: .atomic)
            watcher.poke()
            // Keep delivery queued on main until after the URL switch.
            Thread.sleep(forTimeInterval: 0.5)
            watcher.retarget(to: destination)
            try await Task.sleep(for: .milliseconds(400))
            #expect(counter.count == 0)
            try Data("old file changed again".utf8).write(to: url, options: .atomic)
            try await Task.sleep(for: .milliseconds(400))
            #expect(counter.count == 0)
            try Data("new file changed".utf8).write(to: destination, options: .atomic)
            try await waitUntil { counter.count == 1 }
        }
    }

    @Test("A folder removed and later recreated with the file in it is still watched")
    func folderRemovedAndRecreated() async throws {
        try await withFile { url in
            // A build that empties its output folder: watch out/doc.pdf, not a
            // file at the top of the scratch folder, so the folder can go.
            let folder = url.deletingLastPathComponent().appendingPathComponent("out", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let doc = folder.appendingPathComponent("doc.pdf")
            try Data("first build".utf8).write(to: doc)

            let counter = Counter()
            let watcher = FileWatcher(url: doc) { counter.count += 1 }
            defer { watcher.stop() }
            try await Task.sleep(for: .milliseconds(100))

            try FileManager.default.removeItem(at: folder)
            // Well past the quick reopen tries (five, 0.2 s apart).
            try await Task.sleep(for: .milliseconds(2000))
            #expect(counter.count == 0)

            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("second build, a different size".utf8).write(to: doc)
            try await waitUntil(seconds: 10) { counter.count >= 1 }

            // And it keeps watching the recreated file.
            let seen = counter.count
            try Data("third build, different again".utf8).write(to: doc, options: .atomic)
            try await waitUntil(seconds: 10) { counter.count > seen }
        }
    }

    @Test("Retries for a missing file end with stop(), and do not keep a dropped watcher alive")
    func retriesEndWithStop() async throws {
        try await withFile { url in
            let folder = url.deletingLastPathComponent()
            let missing = folder.appendingPathComponent("gone", isDirectory: true)
                .appendingPathComponent("later.pdf")
            let counter = Counter()
            let watcher = FileWatcher(url: missing) { counter.count += 1 }
            // Past the quick tries, into the slow ones.
            try await Task.sleep(for: .milliseconds(1500))
            watcher.stop()
            try FileManager.default.createDirectory(at: missing.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data("arrived after the stop".utf8).write(to: missing)
            try await Task.sleep(for: .milliseconds(2500))
            #expect(counter.count == 0)

            // Never stopped, only released: a pending retry holds it weakly.
            weak var dropped: FileWatcher?
            do {
                let other = FileWatcher(url: folder.appendingPathComponent("nowhere/x.pdf")) {
                    counter.count += 1
                }
                dropped = other
                try await Task.sleep(for: .milliseconds(1500))
            }
            try await waitUntil { dropped == nil }
        }
    }
}
