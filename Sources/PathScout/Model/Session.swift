import AppKit
import Observation
import SwiftUI

/// Everything needed to reopen a browser window the way it was left:
/// panes, tabs (folder, view, sort, icon size, hidden files), shelves, splits and modules.
struct SessionState: Codable {
    struct Tab: Codable {
        var path: String
        var view: String
        var iconSize: Double
        var sortKey: String
        var ascending: Bool
        var showHidden: Bool
    }

    struct Pane: Codable {
        var tabs: [Tab]
        var selected: Int
    }

    var panes: [Pane]
    var dualPane: Bool
    var verticalSplit: Bool
    var splitFraction: Double
    var activePane: Int
    var showSidebar: Bool
    var showRightShelf: Bool
    var showBottomShelf: Bool
    var showBookmarksBar: Bool
    var bottomShelfHeight: Double
    var rightShelfWidth: Double
    var sidebarModuleHeight: Double
    var rightTop: String
    var rightBottom: String
    var bottom: String
    var sidebar: String?
}

enum SessionStore {
    private static let key = "session.v1"

    static func load() -> SessionState? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(SessionState.self, from: data)
    }

    static func save(_ state: SessionState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

/// Sort column <-> string, so a tab's sort order can be saved.
enum SortKeys {
    private static let all: [(String, PartialKeyPath<FileItem>)] = [
        ("name", \FileItem.name), ("modified", \FileItem.modified), ("size", \FileItem.sortSize),
        ("kind", \FileItem.kind), ("created", \FileItem.created),
    ]

    static func key(of comparator: KeyPathComparator<FileItem>?) -> String {
        guard let comparator else { return "name" }
        return all.first { $0.1 == comparator.keyPath }?.0 ?? "name"
    }

    static func comparator(_ key: String, ascending: Bool) -> KeyPathComparator<FileItem> {
        let order: SortOrder = ascending ? .forward : .reverse
        switch key {
        case "modified": return KeyPathComparator(\FileItem.modified, order: order)
        case "size": return KeyPathComparator(\FileItem.sortSize, order: order)
        case "kind": return KeyPathComparator(\FileItem.kind, comparator: .localizedStandard, order: order)
        case "created": return KeyPathComparator(\FileItem.created, order: order)
        default: return KeyPathComparator(\FileItem.name, comparator: .localizedStandard, order: order)
        }
    }
}

/// The deepest folder of `path` that still exists (folders may have been moved or unmounted).
func existingFolder(_ path: String) -> URL {
    var url = URL(fileURLWithPath: path)
    while !dirExists(url) && url.path != "/" { url = url.deletingLastPathComponent() }
    return url
}

@MainActor
extension SessionState {
    func makePanes() -> [PaneModel]? {
        guard panes.count == 2 else { return nil }
        let built = panes.compactMap { pane -> PaneModel? in
            let tabs = pane.tabs.map { t -> BrowserTab in
                let tab = BrowserTab(url: existingFolder(t.path), viewMode: ViewMode(rawValue: t.view), showHidden: t.showHidden)
                tab.iconSize = t.iconSize
                tab.sortOrder = [SortKeys.comparator(t.sortKey, ascending: t.ascending)]
                return tab
            }
            guard !tabs.isEmpty else { return nil }
            return PaneModel(tabs: tabs, selected: min(max(pane.selected, 0), tabs.count - 1))
        }
        return built.count == 2 ? built : nil
    }
}

@MainActor
extension WindowModel {
    func makeSession() -> SessionState {
        SessionState(
            panes: panes.map { pane in
                SessionState.Pane(
                    tabs: pane.tabs.map { tab in
                        SessionState.Tab(
                            path: tab.url.path,
                            view: tab.viewMode.rawValue,
                            iconSize: tab.iconSize,
                            sortKey: SortKeys.key(of: tab.sortOrder.first),
                            ascending: tab.sortOrder.first?.order != .reverse,
                            showHidden: tab.showHidden)
                    },
                    selected: pane.tabs.firstIndex { $0.id == pane.selectedTabID } ?? 0)
            },
            dualPane: dualPane,
            verticalSplit: verticalSplit,
            splitFraction: Double(splitFraction),
            activePane: activePaneIndex,
            showSidebar: showSidebar,
            showRightShelf: showRightShelf,
            showBottomShelf: showBottomShelf,
            showBookmarksBar: showBookmarksBar,
            bottomShelfHeight: Double(bottomShelfHeight),
            rightShelfWidth: Double(rightShelfWidth),
            sidebarModuleHeight: Double(sidebarModuleHeight),
            rightTop: rightTopModule.rawValue,
            rightBottom: rightBottomModule.rawValue,
            bottom: bottomModule.rawValue,
            sidebar: sidebarModule?.rawValue)
    }

    /// Applies everything except the panes (those are built in `init`).
    func apply(_ s: SessionState) {
        verticalSplit = s.verticalSplit
        splitFraction = CGFloat(min(max(s.splitFraction, 0.15), 0.85))
        activePaneIndex = min(max(s.activePane, 0), 1)
        showSidebar = s.showSidebar
        showBottomShelf = s.showBottomShelf
        showBookmarksBar = s.showBookmarksBar
        bottomShelfHeight = CGFloat(s.bottomShelfHeight)
        rightShelfWidth = CGFloat(s.rightShelfWidth)
        sidebarModuleHeight = CGFloat(s.sidebarModuleHeight)
        rightTopModule = ShelfModule(rawValue: s.rightTop) ?? .preview
        rightBottomModule = ShelfModule(rawValue: s.rightBottom) ?? .info
        bottomModule = ShelfModule(rawValue: s.bottom) ?? .shell
        sidebarModule = s.sidebar.flatMap(ShelfModule.init(rawValue:))
    }

    /// Re-arms itself on every change to anything `makeSession` reads, saving shortly after.
    func observeSession() {
        withObservationTracking {
            _ = makeSession()
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.scheduleSave()
                    self?.observeSession()
                }
            }
        }
    }

    func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveSession() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func saveSession() {
        guard persists else { return }
        SessionStore.save(makeSession())
    }
}

/// List view column widths, order and visibility, shared by all list views.
enum ListColumnsStore {
    private static let key = "listColumns.v1"

    static func load() -> TableColumnCustomization<FileItem> {
        guard !LaunchOptions.isDebugLaunch, let data = UserDefaults.standard.data(forKey: key),
              let value = try? JSONDecoder().decode(TableColumnCustomization<FileItem>.self, from: data)
        else { return TableColumnCustomization<FileItem>() }
        return value
    }

    static let resetNotification = Notification.Name("PathScout.resetListColumns")

    /// Back to the default widths, order and visibility in every open list view.
    @MainActor
    static func reset() {
        UserDefaults.standard.removeObject(forKey: key)
        NotificationCenter.default.post(name: resetNotification, object: nil)
    }

    static func save(_ value: TableColumnCustomization<FileItem>) {
        guard !LaunchOptions.isDebugLaunch, let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
