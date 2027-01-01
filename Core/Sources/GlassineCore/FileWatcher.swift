import Foundation

/// Watches one file and reports when its contents actually changed.
///
/// NSFilePresenter is not enough: `presentedItemDidChange` only fires for
/// writers that go through NSFileCoordinator, which text editors and AI command
/// line tools generally do not. So this watches the vnode directly -- and also
/// the containing directory, because the common "atomic save" (write a temp
/// file, rename it into place) leaves the original vnode untouched and shows up
/// only as a write on the directory.
///
/// Either vnode can go away under it: the file is replaced, or the whole
/// directory is removed and made again (a build that empties its output
/// folder). Both descriptors are then reopened by path, quickly at first and
/// then, while the file is still missing, every `slowReopenDelay` until it
/// comes back or the watcher stops.
///
/// Every event is debounced and gated on the file's identity, mtime and size.
/// `@unchecked Sendable` because it really is: every mutable field is touched
/// only on `queue` (or before that queue starts), which is exactly what the
/// note below the properties says.
public final class FileWatcher: @unchecked Sendable {

    /// The reader and watcher must agree on what counts as a new revision.
    /// An atomic replacement can preserve both length and modification time.
    public struct Signature: Equatable, Sendable {
        private let device: dev_t
        private let inode: ino_t
        private let seconds: Int
        private let nanoseconds: Int
        private let size: off_t

        public init?(url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
            size = info.st_size
        }

        /// Only for a known move. Across volumes a move copies the file, so
        /// its device and inode change even when its contents do not.
        public func matchesCrossVolumeMove(from old: Signature) -> Bool {
            device != old.device && size == old.size &&
                seconds == old.seconds && nanoseconds == old.nanoseconds
        }
    }

    private static let debounce: TimeInterval = 0.25
    private static let reopenDelay: TimeInterval = 0.2
    private static let maxReopenAttempts = 5
    private static let slowReopenDelay: TimeInterval = 1.5

    /// Delivered on the main actor.
    private let onChange: @MainActor @Sendable () -> Void
    private let queue = DispatchQueue(label: "com.epps.Glassine.FileWatcher")

    // Everything below is touched only on `queue` (or before it starts).
    private var url: URL
    private var fileSource: DispatchSourceFileSystemObject?
    private var directorySource: DispatchSourceFileSystemObject?
    private var signature: Signature?
    private var pending: DispatchWorkItem?
    private var reopenAttempts = 0
    /// Bumped by every `scheduleReopen()`, so only the latest scheduled retry
    /// runs: one chain of retries, never several.
    private var reopenGeneration = 0
    private var stopped = false
    /// Bumped by `acceptCurrentState()` and `retarget(to:)`. A change already on
    /// its way to the main actor carries the epoch it was seen in, and is dropped
    /// there if the owner has since accepted that state or changed the URL.
    private var epoch = 0

    public convenience init(url: URL, onChange: @escaping @MainActor @Sendable () -> Void) {
        self.init(url: url, baseline: Signature(url: url), onChange: onChange)
    }

    /// Compare the revision seen at read time with the path after the
    /// descriptors are armed. A write in between produces no vnode event.
    public init(url: URL, baseline: Signature?, onChange: @escaping @MainActor @Sendable () -> Void) {
        self.url = url
        self.onChange = onChange
        self.signature = baseline
        queue.async { [weak self] in
            self?.openSources()
            self?.scheduleNotify()
        }
    }

    /// Not `stop()`: the last reference can be dropped from inside one of the
    /// watcher's own queue blocks, and then `queue.sync` would deadlock on the
    /// serial queue it is already running on. Nothing else can reach these
    /// fields during deinit, so touch them directly.
    deinit {
        stopped = true
        pending?.cancel()
        fileSource?.cancel()
        directorySource?.cancel()
    }

    public func stop() {
        queue.sync {
            guard !stopped else { return }
            stopped = true
            pending?.cancel()
            pending = nil
            fileSource?.cancel()
            fileSource = nil
            directorySource?.cancel()
            directorySource = nil
        }
    }

    /// Follow the owner's new URL, adopting its current state. Retire queued
    /// checks and deliveries from the old file before returning, just as for
    /// an accepted save. The watcher's queue never waits on the main actor.
    @discardableResult
    public func retarget(to newURL: URL) -> Signature? {
        queue.sync {
            guard !self.stopped else { return nil }
            self.pending?.cancel()
            self.pending = nil
            self.epoch &+= 1
            self.url = newURL
            self.signature = Signature(url: newURL)
            self.fileSource?.cancel()
            self.fileSource = nil
            self.directorySource?.cancel()
            self.directorySource = nil
            self.reopenAttempts = 0
            self.openSources()
            self.scheduleNotify()
            return self.signature
        }
    }

    /// Take the file as it is now as the baseline, and drop any change already
    /// seen but not yet delivered. For an owner that has just written the file
    /// itself (Glassine saving highlights into a PDF), so its own save is not
    /// reported back to it as somebody else's.
    ///
    /// A Save As can finish before the watcher has moved to the destination.
    /// Never return the old path's signature as the state of the new file.
    /// Synchronous, so that by the time it returns no earlier change can still
    /// arrive. Safe from the main actor: the watcher's queue never waits on main.
    @discardableResult
    public func acceptCurrentState(at expectedURL: URL? = nil) -> Signature? {
        queue.sync {
            guard !stopped, expectedURL == nil || expectedURL == url else { return nil }
            pending?.cancel()
            pending = nil
            signature = Signature(url: url)
            epoch &+= 1
            return signature
        }
    }

    /// Ask for a check now (the NSFilePresenter callback routes in here so both
    /// paths share one debounce and one signature gate).
    public func poke() {
        queue.async { [weak self] in self?.scheduleNotify() }
    }

    // MARK: Sources

    private func openSources() {
        guard !stopped else { return }

        if fileSource == nil {
            let descriptor = open(url.path, O_EVTONLY)
            if descriptor >= 0 {
                let source = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: descriptor,
                    eventMask: [.write, .extend, .attrib, .delete, .rename, .revoke],
                    queue: queue)
                source.setEventHandler { [weak self] in self?.handleFileEvent() }
                source.setCancelHandler { close(descriptor) }
                fileSource = source
                source.resume()
            }
        }

        if directorySource == nil {
            let directory = url.deletingLastPathComponent()
            let descriptor = open(directory.path, O_EVTONLY)
            if descriptor >= 0 {
                // Delete, rename and revoke are the directory itself going away;
                // a write is something inside it changing.
                let source = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: descriptor,
                    eventMask: [.write, .delete, .rename, .revoke],
                    queue: queue)
                source.setEventHandler { [weak self] in self?.handleDirectoryEvent() }
                source.setCancelHandler { close(descriptor) }
                directorySource = source
                source.resume()
            }
        }

        if fileSource != nil && directorySource != nil {
            reopenAttempts = 0
        } else {
            scheduleReopen()
        }
    }

    private func handleFileEvent() {
        guard !stopped, let source = fileSource else { return }
        let flags = source.data
        // The vnode we hold is gone (renamed over, deleted, or unmounted): drop
        // it and pick up whatever now lives at the path.
        if !flags.isDisjoint(with: [.delete, .rename, .revoke]) {
            source.cancel()
            fileSource = nil
            reopenAttempts = 0
            scheduleReopen()
        }
        scheduleNotify()
    }

    private func handleDirectoryEvent() {
        guard !stopped, let source = directorySource else { return }
        // The directory itself was removed or moved. Its descriptor names a
        // vnode nothing will write to again, and the file descriptor (if any)
        // no longer belongs to the path: drop both and find the path again.
        if !source.data.isDisjoint(with: [.delete, .rename, .revoke]) {
            source.cancel()
            directorySource = nil
            fileSource?.cancel()
            fileSource = nil
            reopenAttempts = 0
            scheduleReopen()
        }
        scheduleNotify()
    }

    /// Retry `openSources()` later. The quick tries cover an atomic save's
    /// moment without a file. After them, keep trying slowly only while the
    /// file itself is missing: nothing left open would report its return. A
    /// directory that cannot be opened while the file can (a sandbox may allow
    /// one and not the other) gets only the quick tries, so it cannot poll
    /// for ever.
    private func scheduleReopen() {
        guard !stopped else { return }
        let quick = reopenAttempts < Self.maxReopenAttempts
        guard quick || fileSource == nil else { return }
        reopenAttempts += 1
        reopenGeneration &+= 1
        let generation = reopenGeneration
        let delay = quick ? Self.reopenDelay : Self.slowReopenDelay
        // Weak, so a pending retry neither keeps the watcher alive nor runs
        // after it is gone; `stopped` ends the chain after `stop()`.
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.stopped, generation == self.reopenGeneration,
                  self.fileSource == nil || self.directorySource == nil else { return }
            let fileWasMissing = self.fileSource == nil
            self.openSources()
            // Nothing may have reported the file's return (the directory
            // source was not open when it was written), so check it now.
            if fileWasMissing && self.fileSource != nil { self.scheduleNotify() }
        }
    }

    private func scheduleNotify() {
        guard !stopped else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.stopped else { return }
            self.pending = nil
            // A file recreated at the same path needs a fresh descriptor.
            if self.fileSource == nil {
                self.reopenAttempts = 0
                self.openSources()
            }
            guard let current = Signature(url: self.url), current != self.signature else {
                return
            }
            self.signature = current
            let notify = self.onChange
            let seenIn = self.epoch
            // The work item runs on the watcher's private queue; hop to main,
            // where the callback is declared to run -- unless, by the time it
            // gets there, the watcher has been stopped or the owner has claimed
            // this state of the file as its own write.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isLive(epoch: seenIn) else { return }
                MainActor.assumeIsolated { notify() }
            }
        }
        pending = work
        queue.asyncAfter(deadline: .now() + Self.debounce, execute: work)
    }

    private func isLive(epoch seenIn: Int) -> Bool {
        queue.sync { !stopped && epoch == seenIn }
    }
}
