import Foundation

struct OpError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Synchronous file operations. Callers run them off the main thread.
enum FileOps {
    private static var fm: FileManager { .default }

    static let archiveExtensions: Set<String> = ["zip", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz"]

    static func isArchive(_ url: URL) -> Bool { archiveExtensions.contains(url.pathExtension.lowercased()) }

    /// "name.ext" -> "name 2.ext", "name 3.ext", ... until free.
    static func uniqueURL(_ desired: URL) -> URL {
        guard itemExists(desired) else { return desired }
        let dir = desired.deletingLastPathComponent()
        let isDir = dirExists(desired) && !isPackage(desired)
        let ext = isDir ? "" : desired.pathExtension
        let base = ext.isEmpty ? desired.lastPathComponent : desired.deletingPathExtension().lastPathComponent
        var i = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)"
            let candidate = dir.appendingPathComponent(name)
            if !itemExists(candidate) { return candidate }
            i += 1
        }
    }

    private static func sameFolder(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.path == b.standardizedFileURL.path
    }

    private static func checkNotInsideItself(_ src: URL, _ dir: URL) throws {
        let s = src.standardizedFileURL.path
        let d = dir.standardizedFileURL.path
        if d == s || d.hasPrefix(s + "/") {
            throw OpError("“\(src.lastPathComponent)” can't be copied or moved into itself.")
        }
    }

    static func copy(_ urls: [URL], to dir: URL) throws -> [URL] {
        try urls.map { src in
            try checkNotInsideItself(src, dir)
            let dest = uniqueURL(dir.appendingPathComponent(src.lastPathComponent))
            try fm.copyItem(at: src, to: dest)
            return dest
        }
    }

    static func move(_ urls: [URL], to dir: URL) throws -> [URL] {
        try urls.compactMap { src in
            if sameFolder(src.deletingLastPathComponent(), dir) { return nil }
            try checkNotInsideItself(src, dir)
            let dest = uniqueURL(dir.appendingPathComponent(src.lastPathComponent))
            try fm.moveItem(at: src, to: dest)
            return dest
        }
    }

    static func trash(_ urls: [URL]) throws {
        for u in urls { try fm.trashItem(at: u, resultingItemURL: nil) }
    }

    static func duplicate(_ urls: [URL]) throws -> [URL] {
        try urls.map { src in
            let dir = src.deletingLastPathComponent()
            let isDir = dirExists(src) && !isPackage(src)
            let ext = isDir ? "" : src.pathExtension
            let base = ext.isEmpty ? src.lastPathComponent : src.deletingPathExtension().lastPathComponent
            let name = ext.isEmpty ? "\(base) copy" : "\(base) copy.\(ext)"
            let dest = uniqueURL(dir.appendingPathComponent(name))
            try fm.copyItem(at: src, to: dest)
            return dest
        }
    }

    static func newFolder(named name: String, in dir: URL) throws -> URL {
        let dest = uniqueURL(dir.appendingPathComponent(try validName(name)))
        try fm.createDirectory(at: dest, withIntermediateDirectories: false)
        return dest
    }

    static func newFile(named name: String, in dir: URL) throws -> URL {
        let dest = uniqueURL(dir.appendingPathComponent(try validName(name)))
        guard fm.createFile(atPath: dest.path, contents: Data()) else {
            throw OpError("Couldn't create “\(dest.lastPathComponent)”.")
        }
        return dest
    }

    static func newFolder(containing urls: [URL], in dir: URL) throws -> URL {
        let folder = try newFolder(named: "New Folder With Items", in: dir)
        _ = try move(urls, to: folder)
        return folder
    }

    static func validName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw OpError("The name can't be empty.") }
        guard !name.contains("/"), !name.contains(":") else { throw OpError("Names can't contain “/” or “:”.") }
        guard name != ".", name != ".." else { throw OpError("“\(name)” is a reserved name.") }
        return name
    }

    static func rename(_ url: URL, to raw: String) throws -> URL {
        let name = try validName(raw)
        let dest = url.deletingLastPathComponent().appendingPathComponent(name)
        if name == url.lastPathComponent { return url }
        let caseOnly = name.lowercased() == url.lastPathComponent.lowercased()
        if !caseOnly, itemExists(dest) {
            throw OpError("The name “\(name)” is already taken. Please choose a different name.")
        }
        try fm.moveItem(at: url, to: dest)
        return dest
    }

    /// Renames many items. Goes through temporary names first so swaps like a<->b work.
    static func batchRename(_ pairs: [(URL, String)]) throws -> [URL] {
        let changes = pairs.filter { $0.0.lastPathComponent != $0.1 }
        var temps: [(URL, String)] = []
        for (url, name) in changes {
            let tmp = url.deletingLastPathComponent().appendingPathComponent(".pathscout-\(UUID().uuidString)")
            try fm.moveItem(at: url, to: tmp)
            temps.append((tmp, name))
        }
        var results: [URL] = []
        for (tmp, name) in temps {
            let dest = tmp.deletingLastPathComponent().appendingPathComponent(try validName(name))
            let final = itemExists(dest) ? uniqueURL(dest) : dest
            try fm.moveItem(at: tmp, to: final)
            results.append(final)
        }
        return results
    }

    static func makeAlias(_ urls: [URL]) throws -> [URL] {
        try urls.map { src in
            let dest = uniqueURL(src.deletingLastPathComponent().appendingPathComponent(src.lastPathComponent + " alias"))
            let data = try src.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
            try URL.writeBookmarkData(data, to: dest)
            return dest
        }
    }

    static func makeSymlink(_ urls: [URL]) throws -> [URL] {
        try urls.map { src in
            let dest = uniqueURL(src.deletingLastPathComponent().appendingPathComponent(src.lastPathComponent + " symlink"))
            try fm.createSymbolicLink(at: dest, withDestinationURL: src)
            return dest
        }
    }

    static func compress(_ urls: [URL]) throws -> URL {
        guard let first = urls.first else { throw OpError("Nothing to compress.") }
        let dir = first.deletingLastPathComponent()
        if urls.count == 1 {
            let dest = uniqueURL(dir.appendingPathComponent(first.lastPathComponent + ".zip"))
            // --keepParent keeps a folder's own name in the archive; for a single file it would
            // wrap the file in its parent folder, so it is only used for folders.
            let keepParent = dirExists(first) ? ["--keepParent"] : []
            try Shell.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc"] + keepParent + [first.path, dest.path])
            return dest
        }
        let dest = uniqueURL(dir.appendingPathComponent("Archive.zip"))
        try Shell.run("/usr/bin/zip", ["-r", "-y", "-q", dest.path] + urls.map(\.lastPathComponent), cwd: dir)
        return dest
    }

    /// Expands next to the archive. A single top-level item lands directly in the folder,
    /// otherwise the contents go into a folder named after the archive (like Archive Utility).
    static func decompress(_ archive: URL) throws -> URL {
        let dir = archive.deletingLastPathComponent()
        let staging = dir.appendingPathComponent(".pathscout-expand-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }

        if archive.pathExtension.lowercased() == "zip" {
            try Shell.run("/usr/bin/ditto", ["-x", "-k", archive.path, staging.path])
        } else {
            try Shell.run("/usr/bin/tar", ["-xf", archive.path, "-C", staging.path])
        }

        let contents = try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != "__MACOSX" }
        if contents.count == 1, let only = contents.first {
            let dest = uniqueURL(dir.appendingPathComponent(only.lastPathComponent))
            try fm.moveItem(at: only, to: dest)
            return dest
        }
        var base = archive.lastPathComponent
        for ext in [".tar.gz", ".tar.bz2", ".tar.xz", ".zip", ".tgz", ".tbz", ".tbz2", ".txz", ".tar", ".gz", ".bz2", ".xz"] where base.lowercased().hasSuffix(ext) {
            base = String(base.dropLast(ext.count))
            break
        }
        let dest = uniqueURL(dir.appendingPathComponent(base))
        try fm.createDirectory(at: dest, withIntermediateDirectories: false)
        for item in contents {
            try fm.moveItem(at: item, to: dest.appendingPathComponent(item.lastPathComponent))
        }
        return dest
    }

    static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        let va = try? a.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        let vb = try? b.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        guard let va, let vb else { return false }
        return va.isEqual(vb)
    }

    static func setPermissions(_ urls: [URL], mode: Int, locked: Bool?) throws {
        for u in urls {
            let attrs = try fm.attributesOfItem(atPath: u.path)
            let current = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            let wasLocked = (attrs[.immutable] as? NSNumber)?.boolValue ?? false
            if wasLocked { try fm.setAttributes([.immutable: false], ofItemAtPath: u.path) }
            let newMode = (current & ~0o777) | (mode & 0o777)
            try fm.setAttributes([.posixPermissions: NSNumber(value: newMode)], ofItemAtPath: u.path)
            if locked ?? wasLocked { try fm.setAttributes([.immutable: true], ofItemAtPath: u.path) }
        }
    }

    /// Copies `relPaths` from one root to another, replacing what is there.
    static func sync(relPaths: [String], from src: URL, to dst: URL) throws -> [URL] {
        try relPaths.map { rel in
            let s = src.appendingPathComponent(rel)
            let d = dst.appendingPathComponent(rel)
            try fm.createDirectory(at: d.deletingLastPathComponent(), withIntermediateDirectories: true)
            if itemExists(d) { try fm.removeItem(at: d) }
            try fm.copyItem(at: s, to: d)
            return d
        }
    }
}
