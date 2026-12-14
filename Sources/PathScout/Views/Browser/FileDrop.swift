import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Files PathScout itself put on a drag or the clipboard, so that a temporary copy SwiftUI may
/// hand back (in ~/Library/Caches/com.apple.SwiftUI.Drag-…) can be traced to the real file.
enum InternalDrag {
    private nonisolated(unsafe) static var recent: [URL] = []
    private static let lock = NSLock()

    static func note(_ urls: [URL]) {
        lock.lock(); defer { lock.unlock() }
        recent.append(contentsOf: urls)
        if recent.count > 2000 { recent.removeFirst(recent.count - 2000) }
    }

    static func isSwiftUICopy(_ url: URL) -> Bool {
        url.path.contains("/com.apple.SwiftUI.Drag-")
    }

    /// Replaces SwiftUI's temporary copies with the files they were made from.
    static func originals(_ urls: [URL]) -> [URL] {
        lock.lock(); defer { lock.unlock() }
        return urls.map { url in
            guard isSwiftUICopy(url) else { return url }
            return recent.last { $0.lastPathComponent == url.lastPathComponent } ?? url
        }
    }
}

extension View {
    /// Accepts dropped files as the real file URLs on the drag (SwiftUI's
    /// `dropDestination(for: URL.self)` can hand over a temporary copy instead, which turns a
    /// move into a copy).
    func fileDrop(perform: @escaping ([URL]) -> Bool) -> some View {
        onDrop(of: [.fileURL], isTargeted: nil) { providers in
            let files = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
            guard !files.isEmpty else { return false }
            var loaded = [URL?](repeating: nil, count: files.count)
            let group = DispatchGroup()
            let lock = NSLock()
            for (i, provider) in files.enumerated() {
                group.enter()
                _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                    if let url = object as? URL, url.isFileURL {
                        lock.lock(); loaded[i] = url; lock.unlock()
                    }
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                let urls = loaded.compactMap { $0 }
                if !urls.isEmpty { _ = perform(urls) }
            }
            return true
        }
    }
}
