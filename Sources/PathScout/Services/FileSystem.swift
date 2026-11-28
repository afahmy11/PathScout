import Foundation

enum DirectoryLoader {
    static func load(_ url: URL) throws -> [FileItem] {
        let real = url.listingURL
        let urls = try FileManager.default.contentsOfDirectory(
            at: real, includingPropertiesForKeys: Array(FileItem.resourceKeys), options: [])
        // Keep children under the path the user navigated (e.g. through a symlink).
        let rebase = real.path != url.path
        return urls.compactMap { FileItem(url: rebase ? url.appendingPathComponent($0.lastPathComponent) : $0) }
    }

    /// Listing for a column-view column: sorted by name, folders first.
    static func loadSorted(_ url: URL, showHidden: Bool, foldersFirst: Bool) async -> [FileItem] {
        var list = (try? load(url)) ?? []
        if !showHidden { list = list.filter { !$0.isHidden } }
        list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if foldersFirst { list = list.filter(\.expandable) + list.filter { !$0.expandable } }
        return list
    }

    static func subfolders(of url: URL, includeHidden: Bool) -> [URL] {
        let opts: FileManager.DirectoryEnumerationOptions = includeHidden ? [] : [.skipsHiddenFiles]
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: url.listingURL, includingPropertiesForKeys: keys, options: opts)
        else { return [] }
        return urls
            .filter { u in
                let v = try? u.resourceValues(forKeys: Set(keys))
                return (v?.isDirectory ?? false) && !(v?.isPackage ?? false)
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}

enum FileSizer {
    /// Total size of a file or folder tree. Runs off the main actor and stops early when the task is cancelled.
    static func size(of url: URL) async -> Int64 {
        computeSync(url) { Task.isCancelled }
    }

    static func computeSync(_ url: URL, cancelled: () -> Bool) -> Int64 {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
        if !isDir.boolValue {
            return Int64((try? url.resourceValues(forKeys: keys).fileSize) ?? 0)
        }
        guard let e = FileManager.default.enumerator(at: url.listingURL, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in true })
        else { return 0 }
        var total: Int64 = 0
        var count = 0
        while let f = e.nextObject() as? URL {
            count += 1
            if count % 400 == 0, cancelled() { return total }
            if let v = try? f.resourceValues(forKeys: keys), v.isRegularFile == true {
                total += Int64(v.fileSize ?? 0)
            }
        }
        return total
    }
}

/// Watches one directory with a kqueue-backed dispatch source.
final class DirectoryWatcher {
    private var source: DispatchSourceFileSystemObject?

    init?(url: URL, onChange: @escaping @MainActor () -> Void) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend, .attrib, .link], queue: .main)
        src.setEventHandler { MainActor.assumeIsolated { onChange() } }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    deinit { source?.cancel() }
}

enum Shell {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @discardableResult
    static func run(_ executable: String, _ args: [String], cwd: URL? = nil) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        let out = Pipe()
        let err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let msg = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(message: msg.isEmpty ? "\((executable as NSString).lastPathComponent) failed (exit \(p.terminationStatus))" : msg)
        }
        return String(decoding: outData, as: UTF8.self)
    }
}
