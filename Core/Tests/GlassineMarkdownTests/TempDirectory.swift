import Foundation

/// A scratch directory that cleans itself up.
final class TempDirectory {
    let url: URL

    init() {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlassineMarkdownTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    @discardableResult
    func write(_ data: Data, to name: String) -> URL {
        let file = url.appendingPathComponent(name)
        try? data.write(to: file)
        return file
    }
}
