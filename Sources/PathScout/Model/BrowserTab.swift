import Foundation
import Observation

/// One browser tab: a folder, its listing, selection, history and view settings.
@MainActor
@Observable
final class BrowserTab: Identifiable {
    let id = UUID()
    private(set) var url: URL {
        didSet { if url != oldValue { renamingURL = nil } }
    }
    private(set) var items: [FileItem] = []
    /// `items` after hidden-file filtering, the filter field and sorting.
    private(set) var displayed: [FileItem] = []
    var selection: Set<URL> = []
    /// List view: the row whose name is being edited in place.
    var renamingURL: URL?
    /// Rows to select once they appear in the list (e.g. a renamed file inside an expanded folder).
    @ObservationIgnored private var selectWhenListed: Set<String> = []
    var viewMode: ViewMode {
        didSet { if viewMode != oldValue { columnTrail = [] } }
    }
    var sortOrder: [KeyPathComparator<FileItem>] = [KeyPathComparator(\FileItem.name, comparator: .localizedStandard)] {
        didSet { recompute() }
    }
    var filter = "" {
        didSet { if filter != oldValue { recompute() } }
    }
    var showHidden: Bool {
        didSet { if showHidden != oldValue { recompute(); reloadCounter += 1 } }
    }
    var iconSize: Double = 64
    /// Column view: folders opened to the right of the root column.
    var columnTrail: [URL] = []
    private(set) var folderSizes: [URL: Int64] = [:]
    private(set) var backStack: [URL] = []
    private(set) var forwardStack: [URL] = []
    private(set) var loadError: String?
    private(set) var isLoading = false
    /// Bumped after every reload so dependent views (columns, status bar) refresh.
    private(set) var reloadCounter = 0
    /// List view outline: rows (folders or folder aliases) that are expanded, keyed by row URL.
    private(set) var expanded: Set<URL> = []
    /// Contents of expanded rows, keyed by row URL.
    private(set) var childCache: [URL: [FileItem]] = [:]
    /// `displayed` with the contents of expanded rows inserted below them (list view rows).
    private(set) var listRows: [FileItem] = []

    @ObservationIgnored private var watcher: DirectoryWatcher?
    @ObservationIgnored private var loadToken = UUID()
    @ObservationIgnored private var sizeTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSelection: [String]?
    @ObservationIgnored private var debounce: DispatchWorkItem?
    @ObservationIgnored private var childWatchers: [URL: DirectoryWatcher] = [:]

    init(url: URL, viewMode: ViewMode? = nil, showHidden: Bool? = nil) {
        self.url = url.asDirectory
        self.viewMode = viewMode ?? ViewMode(rawValue: Prefs.d.string(forKey: Prefs.defaultView) ?? "") ?? .list
        self.showHidden = showHidden ?? Prefs.d.bool(forKey: Prefs.showHidden)
        reload()
        watch()
    }

    var title: String { url.displayName }

    // MARK: Navigation

    func navigate(to target: URL, record: Bool = true, select: URL? = nil) {
        let t = target.asDirectory
        if t.path == url.path {
            if let select { selection = Set(items.filter { $0.url.path == select.path }.map(\.url)) }
            return
        }
        if record {
            backStack.append(url)
            forwardStack.removeAll()
        }
        url = t
        selection = []
        columnTrail = []
        folderSizes = [:]
        expanded = []
        childCache = [:]
        childWatchers = [:]
        items = []
        displayed = []
        listRows = []
        pendingSelection = select.map { [$0.standardizedFileURL.path] }
        if !filter.isEmpty { filter = "" }
        reload()
        watch()
        PlacesStore.shared.noteRecent(t)
    }

    func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(url)
        navigate(to: previous, record: false, select: url)
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(url)
        navigate(to: next, record: false)
    }

    var canGoUp: Bool { url.path != "/" }

    func goUp() {
        guard canGoUp else { return }
        navigate(to: url.deletingLastPathComponent(), select: url)
    }

    // MARK: Loading

    func reload(selecting urls: [URL]? = nil) {
        if let urls { pendingSelection = urls.map { $0.standardizedFileURL.path } }
        let target = url
        let token = UUID()
        loadToken = token
        isLoading = true
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<[FileItem], any Error> in
                Result { try DirectoryLoader.load(target) }
            }.value
            guard let self, self.loadToken == token else { return }
            self.finishLoad(result)
        }
    }

    private func finishLoad(_ result: Result<[FileItem], any Error>) {
        isLoading = false
        switch result {
        case .success(let list):
            loadError = nil
            items = list
            recompute()
            if let pending = pendingSelection {
                pendingSelection = nil
                let wanted = Set(pending)
                let found = list.filter { wanted.contains($0.url.standardizedFileURL.path) }.map(\.url)
                if !found.isEmpty { selection = Set(found) }
            } else if viewMode != .columns {
                var valid = Set(list.map(\.url))
                for children in childCache.values { valid.formUnion(children.map(\.url)) }
                let kept = selection.filter { valid.contains($0) }
                if kept.count != selection.count { selection = kept }
            }
            for key in expanded where childCache[key] != nil { refreshChildren(of: key) }
            if Prefs.d.bool(forKey: Prefs.calcSizes) { computeFolderSizes() }
        case .failure(let error):
            items = []
            recompute()
            loadError = Self.describe(error)
        }
        reloadCounter += 1
    }

    /// Error text that keeps the underlying POSIX/Cocoa reason (the top-level message is often just "couldn't be opened").
    static func describe(_ error: any Error) -> String {
        let ns = error as NSError
        var chain: [NSError] = [ns]
        var cur = ns
        while let next = cur.userInfo[NSUnderlyingErrorKey] as? NSError { chain.append(next); cur = next }
        let codes = chain.map { "\($0.domain) \($0.code)" }.joined(separator: " → ")
        return "\(ns.localizedDescription)\n[\(codes)]"
    }

    private func watch() {
        watcher = DirectoryWatcher(url: url) { [weak self] in self?.scheduleReload() }
    }

    private func scheduleReload() {
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.reload() }
        }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    func computeFolderSizes() {
        sizeTask?.cancel()
        let folders = items.filter(\.isBrowsable).map(\.url)
        sizeTask = Task { [weak self] in
            for folder in folders {
                if Task.isCancelled { return }
                let size = await FileSizer.size(of: folder)
                if Task.isCancelled { return }
                self?.folderSizes[folder] = size
            }
        }
    }

    func recompute() {
        var list = items
        let q = filter.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { list = list.filter { $0.name.localizedCaseInsensitiveContains(q) } }
        displayed = arrange(list)
        rebuildRows()
    }

    /// Hidden-file filtering, sorting and folders-first, applied to every outline level.
    private func arrange(_ input: [FileItem]) -> [FileItem] {
        var list = showHidden ? input : input.filter { !$0.isHidden }
        list.sort(using: sortOrder)
        if Prefs.d.bool(forKey: Prefs.foldersFirst) {
            list = list.filter(\.expandable) + list.filter { !$0.expandable }
        }
        return list
    }

    // MARK: Outline (list view disclosure triangles)

    func isExpanded(_ item: FileItem) -> Bool { expanded.contains(item.url) }

    func toggleExpanded(_ item: FileItem) {
        if isExpanded(item) { collapse(item) } else { expand(item) }
    }

    func expand(_ item: FileItem) {
        guard item.expandable, !expanded.contains(item.url) else { return }
        expanded.insert(item.url)
        if childCache[item.url] == nil {
            refreshChildren(of: item.url, from: item.browseURL)
        } else {
            rebuildRows()
        }
    }

    func collapse(_ item: FileItem) {
        guard expanded.contains(item.url) else { return }
        expanded.remove(item.url)
        rebuildRows()
        // Selected rows that just got hidden hand their selection to the collapsed row.
        let visible = Set(listRows.map(\.url))
        let kept = selection.filter { visible.contains($0) || !isInsideOutline($0) }
        if kept.count != selection.count {
            selection = kept.isEmpty ? [item.url] : kept.union([item.url])
        }
    }

    private func isInsideOutline(_ url: URL) -> Bool {
        childCache.values.contains { $0.contains { $0.url == url } }
    }

    /// Loads (or reloads) the contents shown under an expanded row and watches that folder.
    private func refreshChildren(of key: URL, from folder: URL? = nil) {
        let source = folder
            ?? (items.first { $0.url == key } ?? childCache.values.lazy.flatMap { $0 }.first { $0.url == key })?.browseURL
            ?? key
        Task { [weak self] in
            let list = await Task.detached(priority: .userInitiated) { (try? DirectoryLoader.load(source)) ?? [] }.value
            guard let self, self.expanded.contains(key) || self.childCache[key] != nil else { return }
            self.childCache[key] = list
            if self.childWatchers[key] == nil {
                self.childWatchers[key] = DirectoryWatcher(url: source) { [weak self] in self?.refreshChildren(of: key, from: source) }
            }
            self.rebuildRows()
        }
    }

    /// Selects these items as soon as they show up in the list view's rows.
    func selectWhenListed(_ urls: [URL]) {
        selectWhenListed = Set(urls.map(Self.resolvedKey))
    }

    /// Resolves the parent folder (the item itself may not exist yet, e.g. a rename in progress).
    private static func resolvedKey(_ url: URL) -> String {
        url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent).path
    }

    private func applyPendingRowSelection() {
        guard !selectWhenListed.isEmpty else { return }
        // The same folder can be spelled two ways (/private/tmp vs /tmp), so compare resolved paths,
        // only for rows whose name matches.
        let names = Set(selectWhenListed.map { ($0 as NSString).lastPathComponent })
        let found = listRows.filter {
            names.contains($0.name) && selectWhenListed.contains(Self.resolvedKey($0.url))
        }.map(\.url)
        guard !found.isEmpty else { return }
        selectWhenListed = []
        selection = Set(found)
    }

    private func rebuildRows() {
        var rows: [FileItem] = []
        var seen = Set<URL>()
        func add(_ list: [FileItem], depth: Int) {
            for var item in list {
                guard seen.insert(item.url).inserted else { continue }
                item.depth = depth
                rows.append(item)
                if item.expandable, expanded.contains(item.url), let children = childCache[item.url], depth < 40 {
                    add(arrange(children), depth: depth + 1)
                }
            }
        }
        add(displayed, depth: 0)
        listRows = rows
        applyPendingRowSelection()
    }

    // MARK: Selection helpers

    /// Selected URLs in on-screen order.
    var selectedURLs: [URL] { ordered(selection) }

    func ordered(_ urls: Set<URL>) -> [URL] {
        var index: [URL: Int] = [:]
        for (i, item) in listRows.enumerated() { index[item.url] = i }
        return urls.sorted { a, b in
            let ia = index[a] ?? Int.max
            let ib = index[b] ?? Int.max
            return ia != ib ? ia < ib : a.path < b.path
        }
    }

    func item(for url: URL) -> FileItem? { listRows.first { $0.url == url } ?? items.first { $0.url == url } }

    var selectedItems: [FileItem] { listRows.filter { selection.contains($0.url) } }

    /// Folder that "New Folder" / "Paste" act on. In column view that is the selection's column.
    var workingDirectory: URL {
        if viewMode == .columns, let s = selection.first {
            return s.deletingLastPathComponent().asDirectory
        }
        return url
    }
}

@MainActor
@Observable
final class PaneModel: Identifiable {
    let id = UUID()
    var tabs: [BrowserTab]
    var selectedTabID: UUID

    init(url: URL, viewMode: ViewMode? = nil) {
        let tab = BrowserTab(url: url, viewMode: viewMode)
        tabs = [tab]
        selectedTabID = tab.id
    }

    init(tabs: [BrowserTab], selected: Int) {
        self.tabs = tabs
        selectedTabID = tabs[selected].id
    }

    var activeTab: BrowserTab { tabs.first { $0.id == selectedTabID } ?? tabs[0] }

    func addTab(url: URL? = nil) {
        let current = activeTab
        let tab = BrowserTab(url: url ?? current.url, viewMode: current.viewMode, showHidden: current.showHidden)
        if let i = tabs.firstIndex(where: { $0.id == selectedTabID }) {
            tabs.insert(tab, at: i + 1)
        } else {
            tabs.append(tab)
        }
        selectedTabID = tab.id
    }

    @discardableResult
    func closeTab(_ id: UUID) -> Bool {
        guard tabs.count > 1, let i = tabs.firstIndex(where: { $0.id == id }) else { return false }
        tabs.remove(at: i)
        if selectedTabID == id { selectedTabID = tabs[min(i, tabs.count - 1)].id }
        return true
    }

    func closeOtherTabs() {
        tabs = [activeTab]
    }

    func selectTab(offset: Int) {
        guard let i = tabs.firstIndex(where: { $0.id == selectedTabID }) else { return }
        let n = tabs.count
        selectedTabID = tabs[((i + offset) % n + n) % n].id
    }
}
