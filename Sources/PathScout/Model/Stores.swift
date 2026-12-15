import AppKit
import Observation

enum Prefs {
    static let showHidden = "showHidden"
    static let foldersFirst = "foldersFirst"
    static let defaultView = "defaultView"
    static let calcSizes = "calculateFolderSizes"
    static let startPath = "startPath"
    static let dualDefault = "dualPaneDefault"
    static let rightShelfDefault = "rightShelfDefault"

    static func register() {
        UserDefaults.standard.register(defaults: [
            showHidden: false,
            foldersFirst: true,
            defaultView: ViewMode.list.rawValue,
            calcSizes: false,
            startPath: NSHomeDirectory(),
            dualDefault: true,
            rightShelfDefault: true,
            // Launch options such as `--path /some/dir` must not be treated as files to open.
            "NSTreatUnknownArgumentsAsOpen": "NO",
        ])
    }

    static var d: UserDefaults { .standard }
}

/// Sidebar favourites, bookmarks bar, recent folders and mounted volumes. Shared by all windows.
@MainActor
@Observable
final class PlacesStore {
    static let shared = PlacesStore()

    var favorites: [URL] { didSet { Self.save(favorites, key: "favorites") } }
    var bookmarks: [URL] { didSet { Self.save(bookmarks, key: "bookmarks") } }
    var recents: [URL] { didSet { Self.save(recents, key: "recents") } }
    private(set) var volumes: [URL] = []
    /// "123 GB free" per volume, for the sidebar. Measured off the main thread, because
    /// the "important usage" capacity is slow to compute and SwiftUI redraws the sidebar
    /// rows many times a second while a context menu is open.
    private(set) var freeSpace: [URL: String] = [:]

    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var freeSpaceTimer: Timer?
    @ObservationIgnored private var measuringFreeSpace = false

    private init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let defaultsFavorites = [
            home,
            home.appendingPathComponent("Desktop"),
            home.appendingPathComponent("Documents"),
            home.appendingPathComponent("Downloads"),
            URL(fileURLWithPath: "/Applications"),
            home.appendingPathComponent("Pictures"),
            home.appendingPathComponent("Music"),
            home.appendingPathComponent("Movies"),
        ].filter(dirExists).map(\.asDirectory)

        favorites = Self.load("favorites") ?? defaultsFavorites
        bookmarks = Self.load("bookmarks") ?? [
            home, home.appendingPathComponent("Documents"), home.appendingPathComponent("Downloads"),
            URL(fileURLWithPath: "/Applications"),
        ].filter(dirExists).map(\.asDirectory)
        recents = Self.load("recents") ?? []
        refreshVolumes()

        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshVolumes() }
            })
        }
        freeSpaceTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshFreeSpace() }
        }
    }

    func refreshVolumes() {
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeLocalizedNameKey], options: [.skipHiddenVolumes]) ?? []
        volumes = urls.map(\.asDirectory)
        refreshFreeSpace()
    }

    func refreshFreeSpace() {
        guard !measuringFreeSpace else { return }
        measuringFreeSpace = true
        let urls = volumes
        Task.detached(priority: .utility) {
            var result: [URL: String] = [:]
            for url in urls {
                if let text = Self.freeSpaceText(url) { result[url] = text }
            }
            await MainActor.run { [result] in
                self.measuringFreeSpace = false
                // Assign only on change, so an unchanged reading doesn't redraw the sidebar.
                if self.freeSpace != result { self.freeSpace = result }
            }
        }
    }

    private nonisolated static func freeSpaceText(_ url: URL) -> String? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        guard let v = try? url.resourceValues(forKeys: keys) else { return nil }
        if let free = v.volumeAvailableCapacityForImportantUsage { return Fmt.size(free) + " free" }
        if let free = v.volumeAvailableCapacity { return Fmt.size(Int64(free)) + " free" }
        return nil
    }

    func addFavorite(_ url: URL) {
        let u = url.asDirectory
        guard !favorites.contains(where: { $0.path == u.path }) else { return }
        favorites.append(u)
    }

    func removeFavorite(_ url: URL) { favorites.removeAll { $0.path == url.path } }

    func addBookmark(_ url: URL) {
        let u = dirExists(url) ? url.asDirectory : url
        guard !bookmarks.contains(where: { $0.path == u.path }) else { return }
        bookmarks.append(u)
    }

    func removeBookmark(_ url: URL) { bookmarks.removeAll { $0.path == url.path } }

    func noteRecent(_ url: URL) {
        let u = url.asDirectory
        var list = recents.filter { $0.path != u.path }
        list.insert(u, at: 0)
        recents = Array(list.prefix(20))
    }

    func clearRecents() { recents = [] }

    private static func save(_ urls: [URL], key: String) {
        UserDefaults.standard.set(urls.map(\.path), forKey: key)
    }

    private static func load(_ key: String) -> [URL]? {
        guard let paths = UserDefaults.standard.array(forKey: key) as? [String] else { return nil }
        return paths.map { p in
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: p, isDirectory: &isDir)
            return URL(fileURLWithPath: p, isDirectory: isDir.boolValue)
        }
    }
}
