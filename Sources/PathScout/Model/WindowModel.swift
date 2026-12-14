import AppKit
import Observation
import SwiftUI

enum ShelfModule: String, CaseIterable, Identifiable {
    case preview, info, permissions, hex, shell, sizeBrowser, dropStack

    var id: String { rawValue }

    var title: String {
        switch self {
        case .preview: "Preview"
        case .info: "Info"
        case .permissions: "Permissions"
        case .hex: "Hex Viewer"
        case .shell: "Terminal"
        case .sizeBrowser: "Size Browser"
        case .dropStack: "Drop Stack"
        }
    }

    var symbol: String {
        switch self {
        case .preview: "eye"
        case .info: "info.circle"
        case .permissions: "lock.shield"
        case .hex: "number"
        case .shell: "terminal"
        case .sizeBrowser: "chart.bar.xaxis"
        case .dropStack: "tray.full"
        }
    }
}

enum ToolSheet: Identifiable {
    case newFolder(URL)
    case newFile(URL)
    case rename(URL)
    case batchRename([URL])
    case compare(URL, URL)
    case duplicates(URL)
    case goToFolder
    case selectPattern
    case directoryListing(URL)

    var id: String {
        switch self {
        case .newFolder: "newFolder"
        case .newFile: "newFile"
        case .rename: "rename"
        case .batchRename: "batchRename"
        case .compare: "compare"
        case .duplicates: "duplicates"
        case .goToFolder: "goToFolder"
        case .selectPattern: "selectPattern"
        case .directoryListing: "directoryListing"
        }
    }
}

/// State and actions for one browser window.
@MainActor
@Observable
final class WindowModel {
    var panes: [PaneModel]
    var dualPane: Bool
    var verticalSplit = false
    var activePaneIndex = 0
    var showSidebar = true
    var showRightShelf: Bool
    var showBottomShelf = false
    var showBookmarksBar = true
    var rightTopModule: ShelfModule = .preview
    var rightBottomModule: ShelfModule = .info
    var bottomModule: ShelfModule = .shell
    /// Module shown under the sidebar places (nil = none).
    var sidebarModule: ShelfModule?
    var sidebarModuleHeight: CGFloat = 300
    /// Text file open in the Preview module's editor.
    var textEditor: TextEditSession?
    /// Bumped to make Quick Look reload after the file was edited.
    var previewRefresh = 0
    var bottomShelfHeight: CGFloat = 220
    var rightShelfWidth: CGFloat = 300
    /// Share of the browser area taken by the first pane in dual mode.
    var splitFraction: CGFloat = 0.5
    var dropStack: [URL] = []
    var sheet: ToolSheet?
    var alertMessage: String?
    var cutURLs: Set<URL> = []
    private(set) var busyMessage: String?
    /// Bumped to ask the active pane's filter field to take focus.
    var filterFocusRequest = 0
    let shell = ShellSession()

    @ObservationIgnored var paneFrames: [Int: CGRect] = [:]
    @ObservationIgnored private(set) weak var window: NSWindow?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var closeObserver: NSObjectProtocol?
    @ObservationIgnored private var terminateObserver: NSObjectProtocol?
    @ObservationIgnored var saveWork: DispatchWorkItem?
    /// False for scripted/debug launches, which must not read or overwrite the saved session.
    @ObservationIgnored let persists: Bool

    init() {
        let opts = LaunchOptions.consume()
        persists = !LaunchOptions.isDebugLaunch
        let session = persists ? SessionStore.load() : nil
        if let session, let restored = session.makePanes() {
            panes = restored
            dualPane = session.dualPane
            showRightShelf = session.showRightShelf
        } else {
            let start = opts?.path ?? URL(fileURLWithPath: Prefs.d.string(forKey: Prefs.startPath) ?? NSHomeDirectory())
            let startDir = dirExists(start) ? start : FileManager.default.homeDirectoryForCurrentUser
            let second = opts?.secondPath ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
            panes = [
                PaneModel(url: startDir, viewMode: opts?.viewMode),
                PaneModel(url: dirExists(second) ? second : startDir),
            ]
            dualPane = opts?.dual ?? Prefs.d.bool(forKey: Prefs.dualDefault)
            showRightShelf = Prefs.d.bool(forKey: Prefs.rightShelfDefault)
        }
        shell.cwd = panes[0].activeTab.url
        if let session { apply(session) }
        // A module lives in one place only: if the sidebar has it, the right shelf shows something else.
        if let m = sidebarModule, rightTopModule == m || rightBottomModule == m {
            let free = ShelfModule.allCases.filter { $0 != m && $0 != rightTopModule && $0 != rightBottomModule }
            if rightTopModule == m { rightTopModule = free.first ?? .info }
            if rightBottomModule == m { rightBottomModule = free.dropFirst().first ?? .sizeBrowser }
        }
        if persists {
            DispatchQueue.main.async { MainActor.assumeIsolated { self.observeSession() } }
        }
        if let opts, LaunchOptions.isDebugLaunch {
            if let m = opts.bottomModule { bottomModule = m; showBottomShelf = true }
            if let m = opts.rightModule { rightBottomModule = m }
            if opts.vertical { verticalSplit = true }
            if let m = opts.sidebarModule { moveToSidebar(m) }
            if let name = opts.select {
                let tab = panes[0].activeTab
                let target = tab.url.appendingPathComponent(name)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    MainActor.assumeIsolated {
                        tab.reload(selecting: [target])
                        if opts.edit { self.beginEditing(target) }
                    }
                }
            }
            if !opts.expand.isEmpty {
                // Expands rows by name, one level per step (for screenshots of the list outline).
                for (step, name) in opts.expand.enumerated() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 + Double(step) * 0.7) {
                        MainActor.assumeIsolated {
                            let tab = self.panes[0].activeTab
                            if let row = tab.listRows.first(where: { $0.name == name }) { tab.expand(row) }
                        }
                    }
                }
            }
            if let i = CommandLine.arguments.firstIndex(of: "--test-drop"), i + 3 < CommandLine.arguments.count {
                let a = CommandLine.arguments
                let maskName = i + 4 < a.count && !a[i + 4].hasPrefix("--") ? a[i + 4] : "copy"
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    MainActor.assumeIsolated {
                        DebugDrop.run(source: a[i + 1], targetName: a[i + 2], mode: a[i + 3], maskName: maskName, model: self)
                    }
                }
            }
            if let i = CommandLine.arguments.firstIndex(of: "--test-menu"), i + 1 < CommandLine.arguments.count {
                let name = CommandLine.arguments[i + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    MainActor.assumeIsolated { DebugMenu.run(rowName: name, model: self) }
                }
            }
            if let i = CommandLine.arguments.firstIndex(of: "--test-rename"), i + 3 < CommandLine.arguments.count {
                let a = CommandLine.arguments
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    MainActor.assumeIsolated { DebugRename.run(rowName: a[i + 1], how: a[i + 2], newBase: a[i + 3], model: self) }
                }
            }
            if let i = CommandLine.arguments.firstIndex(of: "--test-cut"), i + 2 < CommandLine.arguments.count {
                let a = CommandLine.arguments
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    MainActor.assumeIsolated { DebugCut.run(rowName: a[i + 1], folderName: a[i + 2], model: self) }
                }
            }
            if let i = CommandLine.arguments.firstIndex(of: "--test-view-drop"), i + 2 < CommandLine.arguments.count {
                let a = CommandLine.arguments
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    MainActor.assumeIsolated { DebugDrop.runOnView(source: a[i + 1], targetName: a[i + 2], model: self) }
                }
            }
            if let sheetName = opts.sheet { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { self.openDebugSheet(sheetName) } } }
        }
    }

    // MARK: Panes and tabs

    var activePane: PaneModel { panes[dualPane ? activePaneIndex : 0] }
    var otherPane: PaneModel { panes[dualPane ? 1 - activePaneIndex : 1] }
    var activeTab: BrowserTab { activePane.activeTab }
    var otherTab: BrowserTab { otherPane.activeTab }
    var selectedURLs: [URL] { activeTab.selectedURLs }
    /// The item modules describe: first selected item, else the current folder.
    var focusURL: URL { selectedURLs.first ?? activeTab.url }
    var hasSelection: Bool { !activeTab.selection.isEmpty }

    func activate(pane index: Int) {
        if dualPane, activePaneIndex != index { activePaneIndex = index }
    }

    func toggleDual() {
        dualPane.toggle()
        if !dualPane { activePaneIndex = 0 }
    }

    func swapPanes() {
        panes.swapAt(0, 1)
        if dualPane { activePaneIndex = 1 - activePaneIndex }
    }

    func switchPane() {
        guard dualPane else { return }
        activePaneIndex = 1 - activePaneIndex
    }

    func matchOtherPane() {
        guard dualPane else { return }
        otherTab.navigate(to: activeTab.url)
    }

    /// Tab being dragged in a tab strip (tab drags carry only an opaque marker string).
    @ObservationIgnored var draggedTabID: UUID?

    /// Moves a tab within its pane (to `targetID`'s place) or into another pane (before `targetID`,
    /// or at the end when nil). A pane's last tab can't be moved out.
    func moveTab(_ id: UUID, to dest: PaneModel, at targetID: UUID?) {
        guard let source = panes.first(where: { $0.tabs.contains { $0.id == id } }),
              let from = source.tabs.firstIndex(where: { $0.id == id }) else { return }
        if source === dest {
            if let targetID {
                guard targetID != id, let to = dest.tabs.firstIndex(where: { $0.id == targetID }) else { return }
                dest.tabs.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
            } else {
                dest.tabs.append(dest.tabs.remove(at: from))
            }
            return
        }
        guard source.tabs.count > 1 else { return }
        let tab = source.tabs.remove(at: from)
        if source.selectedTabID == id { source.selectedTabID = source.tabs[min(from, source.tabs.count - 1)].id }
        let to = targetID.flatMap { t in dest.tabs.firstIndex { $0.id == t } } ?? dest.tabs.count
        dest.tabs.insert(tab, at: to)
        dest.selectedTabID = tab.id
        if dualPane, let index = panes.firstIndex(where: { $0 === dest }) { activePaneIndex = index }
    }

    func closeTabOrWindow() {
        if activePane.tabs.count > 1 {
            activePane.closeTab(activePane.selectedTabID)
        } else {
            window?.performClose(nil)
        }
    }

    func setViewMode(_ mode: ViewMode) { activeTab.viewMode = mode }

    func setShowHidden(_ value: Bool) {
        Prefs.d.set(value, forKey: Prefs.showHidden)
        for pane in panes { for tab in pane.tabs { tab.showHidden = value } }
    }

    func refreshAll(selecting urls: [URL] = []) {
        let parents = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL.path })
        for pane in panes {
            for tab in pane.tabs {
                let select = parents.contains(tab.url.standardizedFileURL.path) ? urls : nil
                tab.reload(selecting: select)
            }
        }
    }

    // MARK: Window plumbing

    func attach(_ w: NSWindow) {
        guard window !== w else { return }
        window = w
        w.tabbingMode = .disallowed
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                MainActor.assumeIsolated { self?.handleMouseDown(event) }
                return event
            }
        }
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.detach() }
        }
        if persists {
            // Remembers the window's size and position between launches.
            w.setFrameAutosaveName("PathScout.browser")
            terminateObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.saveSession() }
            }
        }
    }

    private func detach() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        shell.stop()
    }

    /// Clicking anywhere inside a pane makes it the active pane.
    private func handleMouseDown(_ event: NSEvent) {
        guard dualPane, let w = window, event.window === w, let content = w.contentView else { return }
        let p = content.convert(event.locationInWindow, from: nil)
        let point = content.isFlipped ? p : CGPoint(x: p.x, y: content.bounds.height - p.y)
        for (index, frame) in paneFrames where frame.contains(point) {
            activate(pane: index)
            break
        }
    }

    // MARK: Running file operations

    func run(_ label: String, _ work: @escaping @Sendable () throws -> [URL]) {
        busyMessage = label
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<[URL], any Error> in
                Result { try work() }
            }.value
            busyMessage = nil
            switch result {
            case .success(let urls):
                refreshAll(selecting: urls)
            case .failure(let error):
                alertMessage = error.localizedDescription
                refreshAll()
            }
        }
    }

    private func targets(_ urls: [URL]?) -> [URL] { urls ?? selectedURLs }

    // MARK: Opening

    func open(_ urls: [URL]) {
        for u in urls {
            var target = u
            if let v = try? u.resourceValues(forKeys: [.isAliasFileKey, .isSymbolicLinkKey]),
               v.isAliasFile == true, v.isSymbolicLink != true,
               let resolved = try? URL(resolvingAliasFileAt: u) {
                target = resolved
            }
            if isBrowsableFolder(target) {
                if urls.count == 1 { activeTab.navigate(to: target) } else { activePane.addTab(url: target) }
            } else {
                NSWorkspace.shared.open(target)
            }
        }
    }

    func openSelection() {
        let urls = selectedURLs
        if !urls.isEmpty { open(urls) }
    }

    func openInNewTab(_ urls: [URL]? = nil) {
        let list = targets(urls).filter(isBrowsableFolder)
        if list.isEmpty { activePane.addTab(url: nil) }
        for u in list { activePane.addTab(url: u) }
    }

    func openInOtherPane(_ url: URL) {
        if !dualPane { dualPane = true }
        otherTab.navigate(to: url)
    }

    func open(_ urls: [URL], withApplication app: URL) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    func revealInFinder(_ urls: [URL]? = nil) {
        let list = targets(urls)
        NSWorkspace.shared.activateFileViewerSelecting(list.isEmpty ? [activeTab.url] : list)
    }

    func openInTerminal(_ dir: URL? = nil) {
        let folder = dir ?? (selectedURLs.first.flatMap { isBrowsableFolder($0) ? $0 : nil } ?? activeTab.url)
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([folder], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    func quickLook(_ urls: [URL]? = nil) {
        let list = targets(urls)
        guard !list.isEmpty else { return }
        QuickLookController.shared.toggle(list)
    }

    func showInfo() {
        if sidebarModule == .info { showSidebar = true; return }
        showRightShelf = true
        if rightTopModule != .info && rightBottomModule != .info { rightBottomModule = .info }
    }

    // MARK: Sidebar module

    /// Moves a module into the sidebar slot. The shelf slot it leaves gets the module the
    /// sidebar showed before (a swap), or another module that is not on screen yet.
    func moveToSidebar(_ module: ShelfModule) {
        let previous = sidebarModule
        sidebarModule = module
        showSidebar = true
        var onScreen: Set<ShelfModule> = [module, rightTopModule, rightBottomModule]
        func filler() -> ShelfModule {
            if let previous, previous != module, !onScreen.contains(previous) {
                onScreen.insert(previous)
                return previous
            }
            let pick = ShelfModule.allCases.first { !onScreen.contains($0) } ?? .info
            onScreen.insert(pick)
            return pick
        }
        if rightTopModule == module { rightTopModule = filler() }
        if rightBottomModule == module { rightBottomModule = filler() }
        if bottomModule == module { showBottomShelf = false }
    }

    func moveSidebarModuleToShelf() {
        guard let module = sidebarModule else { return }
        sidebarModule = nil
        showRightShelf = true
        if rightTopModule != module && rightBottomModule != module { rightTopModule = module }
    }

    func togglePreviewInSidebar() {
        if sidebarModule == .preview { moveSidebarModuleToShelf() } else { moveToSidebar(.preview) }
    }

    // MARK: Services

    func performService(_ service: SystemService, on urls: [URL]) {
        if !SystemServices.perform(service, on: urls) {
            alertMessage = "The service “\(service.title)” couldn't be run on the selected items."
        }
    }

    // MARK: Contents and editing

    func copyContents(_ urls: [URL]? = nil) {
        guard let url = targets(urls).first(where: { !dirExists($0) }) else { return }
        do { try FileContent.copyToPasteboard(url) } catch { alertMessage = error.localizedDescription }
    }

    /// Opens text files in the built-in editor; anything else opens in its default app.
    func edit(_ url: URL) {
        guard !dirExists(url) else { return }
        if FileContent.kind(of: url) == .text { beginEditing(url) } else { NSWorkspace.shared.open(url) }
    }

    func editSelection() {
        if let url = selectedURLs.first { edit(url) }
    }

    func beginEditing(_ url: URL) {
        if let current = textEditor {
            if current.url.standardizedFileURL.path == url.standardizedFileURL.path {
                showModule(.preview)
                return
            }
            if current.isDirty {
                alertMessage = "Save or discard your changes to “\(current.url.lastPathComponent)” before editing another file."
                showModule(.preview)
                return
            }
        }
        do {
            textEditor = try TextEditSession(url: url)
            showModule(.preview)
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func endEditing() {
        textEditor = nil
        previewRefresh += 1
    }

    func showModule(_ module: ShelfModule) {
        if sidebarModule == module { showSidebar = true; return }
        if rightTopModule == module || rightBottomModule == module { showRightShelf = true; return }
        if bottomModule == module { showBottomShelf = true; return }
        if module == .shell || module == .dropStack {
            bottomModule = module
            showBottomShelf = true
        } else {
            showRightShelf = true
            if rightTopModule != module { rightBottomModule = module }
        }
    }

    // MARK: Create / rename

    func promptNewFolder() { sheet = .newFolder(activeTab.workingDirectory) }
    func promptNewFile() { sheet = .newFile(activeTab.workingDirectory) }

    /// Rename the selection: in place in the list view (one item), otherwise the Rename sheet.
    func beginRename() {
        let urls = selectedURLs
        if urls.count == 1, activeTab.viewMode == .list, activeTab.listRows.contains(where: { $0.url == urls[0] }) {
            beginInlineRename(urls[0], in: activeTab)
        } else if urls.count == 1 {
            sheet = .rename(urls[0])
        } else if urls.count > 1 {
            sheet = .batchRename(urls)
        }
    }

    func beginInlineRename(_ url: URL, in tab: BrowserTab) {
        tab.selection = [url]
        tab.renamingURL = url
    }

    /// Ends an in-place rename; renames the item if the name changed.
    /// (The field also commits when it loses focus, which may be after the rename was already
    /// ended by selecting another row, so this doesn't require `renamingURL` to still be `url`.)
    func commitInlineRename(_ url: URL, in tab: BrowserTab, to raw: String) {
        if tab.renamingURL == url { tab.renamingURL = nil }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != url.lastPathComponent else { return }
        let dest = url.deletingLastPathComponent().appendingPathComponent(name)
        tab.selectWhenListed([dest])
        rename(url, to: name)
    }

    func cancelInlineRename(in tab: BrowserTab) {
        tab.renamingURL = nil
    }

    func createFolder(named name: String, in dir: URL) {
        run("Creating folder…") { [try FileOps.newFolder(named: name, in: dir)] }
    }

    func createFile(named name: String, in dir: URL) {
        run("Creating file…") { [try FileOps.newFile(named: name, in: dir)] }
    }

    func newFolderWithSelection() {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        let dir = activeTab.workingDirectory
        run("Creating folder…") { [try FileOps.newFolder(containing: urls, in: dir)] }
    }

    func rename(_ url: URL, to name: String) {
        Icons.invalidate(url)
        run("Renaming…") { [try FileOps.rename(url, to: name)] }
    }

    func batchRename(_ pairs: [(URL, String)]) {
        run("Renaming \(pairs.count) items…") { try FileOps.batchRename(pairs) }
    }

    // MARK: Copy / move / delete

    func duplicate(_ urls: [URL]? = nil) {
        let list = targets(urls)
        guard !list.isEmpty else { return }
        run("Duplicating…") { try FileOps.duplicate(list) }
    }

    func makeAlias(_ urls: [URL]? = nil) {
        let list = targets(urls)
        guard !list.isEmpty else { return }
        run("Making alias…") { try FileOps.makeAlias(list) }
    }

    func makeSymlink(_ urls: [URL]? = nil) {
        let list = targets(urls)
        guard !list.isEmpty else { return }
        run("Making symbolic link…") { try FileOps.makeSymlink(list) }
    }

    func compress(_ urls: [URL]? = nil) {
        let list = targets(urls)
        guard !list.isEmpty else { return }
        run("Compressing…") { [try FileOps.compress(list)] }
    }

    /// One PDF of the files in order (images and text files as pages), saved next to the first one.
    func createPDF(_ urls: [URL]? = nil) {
        let list = targets(urls)
        guard PDFMaker.canCreate(from: list) else { return }
        run("Creating PDF…") { [try PDFMaker.create(from: list)] }
    }

    func decompress(_ urls: [URL]? = nil) {
        let list = targets(urls).filter(FileOps.isArchive)
        guard !list.isEmpty else { return }
        run("Expanding…") { try list.map { try FileOps.decompress($0) } }
    }

    func trash(_ urls: [URL]? = nil) {
        let list = targets(urls)
        guard !list.isEmpty else { return }
        run("Moving to Trash…") {
            try FileOps.trash(list)
            return []
        }
    }

    func copyToOtherPane(_ urls: [URL]? = nil) {
        let list = targets(urls)
        guard dualPane, !list.isEmpty else { return }
        let dest = otherTab.url
        run("Copying…") { try FileOps.copy(list, to: dest) }
    }

    func moveToOtherPane(_ urls: [URL]? = nil) {
        let list = targets(urls)
        guard dualPane, !list.isEmpty else { return }
        let dest = otherTab.url
        run("Moving…") { try FileOps.move(list, to: dest) }
    }

    /// Finder rules: same volume moves, other volume copies, ⌥ forces a copy.
    @discardableResult
    func handleDrop(_ dropped: [URL], into dir: URL) -> Bool {
        let destPath = dir.standardizedFileURL.path
        if CommandLine.arguments.contains("--log-drops") { print("drop: received \(dropped.map(\.path)) into \(dir.lastPathComponent)") }
        let sources = InternalDrag.originals(dropped).map(\.normalizedFileURL).filter { u in
            u.isFileURL
                && u.standardizedFileURL.path != destPath
                && u.deletingLastPathComponent().standardizedFileURL.path != destPath
        }
        guard !sources.isEmpty, dirExists(dir) else { return false }
        let forceCopy = NSEvent.modifierFlags.contains(.option)
        if !forceCopy, FileOps.sameVolume(sources[0], dir) {
            run("Moving…") { try FileOps.move(sources, to: dir) }
        } else {
            run("Copying…") { try FileOps.copy(sources, to: dir) }
        }
        return true
    }

    // MARK: Pasteboard

    func copyToPasteboard(_ urls: [URL]? = nil, cut: Bool = false) {
        let list = targets(urls)
        guard !list.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(list.map { $0 as NSURL })
        cutURLs = cut ? Set(list) : []
    }

    /// Item providers for SwiftUI's Copy/Cut commands (⌘C/⌘X). SwiftUI turns file providers into
    /// temporary copies of the files (in ~/Library/Caches/com.apple.SwiftUI.Drag-…), so pasting
    /// after ⌘X moved that copy and left the original behind. Right after SwiftUI has written the
    /// clipboard, it is rewritten with the files' own URLs, as the context menu's Copy/Cut do.
    func pasteboardProviders(cut: Bool) -> [NSItemProvider] {
        let list = selectedURLs
        guard !list.isEmpty else { return [] }
        InternalDrag.note(list)
        DispatchQueue.main.async { MainActor.assumeIsolated { self.copyToPasteboard(list, cut: cut) } }
        cutURLs = cut ? Set(list) : []
        return list.map { url in
            let provider = NSItemProvider(object: url as NSURL)
            provider.suggestedName = url.lastPathComponent
            return provider
        }
    }

    var canPaste: Bool {
        NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    func paste(into dir: URL? = nil) {
        let dest = dir ?? activeTab.workingDirectory
        let pb = NSPasteboard.general
        guard let read = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !read.isEmpty else { return }
        let urls = InternalDrag.originals(read)
        let paths = Set(urls.map(\.standardizedFileURL.path))
        let isCut = !cutURLs.isEmpty && Set(cutURLs.map(\.standardizedFileURL.path)) == paths
        if isCut {
            cutURLs = []
            run("Moving…") { try FileOps.move(urls, to: dest) }
        } else {
            run("Copying…") { try FileOps.copy(urls, to: dest) }
        }
    }

    func copyPath(_ urls: [URL]? = nil) {
        let list = targets(urls)
        let text = (list.isEmpty ? [activeTab.url] : list).map(\.path).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Selection

    func invertSelection() {
        let tab = activeTab
        tab.selection = Set(tab.displayed.map(\.url)).subtracting(tab.selection)
    }

    func selectAll() { activeTab.selection = Set(activeTab.displayed.map(\.url)) }
    func deselectAll() { activeTab.selection = [] }

    // MARK: Tags, permissions

    func setTag(_ tag: String, on urls: [URL], enabled: Bool) {
        run(enabled ? "Adding tag…" : "Removing tag…") {
            for u in urls {
                var tags = FileTags.get(u).filter { $0 != tag }
                if enabled { tags.append(tag) }
                try FileTags.set(tags, on: u)
            }
            return []
        }
    }

    func clearTags(_ urls: [URL]) {
        run("Removing tags…") {
            for u in urls { try FileTags.set([], on: u) }
            return []
        }
    }

    func setPermissions(_ urls: [URL], mode: Int, locked: Bool) {
        run("Changing permissions…") {
            try FileOps.setPermissions(urls, mode: mode, locked: locked)
            return []
        }
    }

    // MARK: Drop stack, sidebar, bookmarks

    func addToDropStack(_ urls: [URL]? = nil) {
        for u in targets(urls).map(\.normalizedFileURL) where !dropStack.contains(where: { $0.path == u.path }) {
            dropStack.append(u)
        }
        let visible = (showBottomShelf && bottomModule == .dropStack)
            || (showRightShelf && (rightTopModule == .dropStack || rightBottomModule == .dropStack))
        if !visible {
            bottomModule = .dropStack
            showBottomShelf = true
        }
    }

    func transferDropStack(move: Bool) {
        let items = dropStack
        let dest = activeTab.url
        guard !items.isEmpty else { return }
        if move {
            run("Moving…") { try FileOps.move(items, to: dest) }
            dropStack = []
        } else {
            run("Copying…") { try FileOps.copy(items, to: dest) }
        }
    }

    func addToSidebar(_ urls: [URL]? = nil) {
        let list = targets(urls)
        for u in (list.isEmpty ? [activeTab.url] : list) where dirExists(u) { PlacesStore.shared.addFavorite(u) }
    }

    func addBookmark(_ urls: [URL]? = nil) {
        let list = targets(urls)
        for u in (list.isEmpty ? [activeTab.url] : list) { PlacesStore.shared.addBookmark(u) }
        showBookmarksBar = true
    }

    // MARK: Tools

    func openBatchRename() {
        let urls = selectedURLs
        sheet = .batchRename(urls.isEmpty ? activeTab.displayed.map(\.url) : urls)
    }

    func openCompare() {
        sheet = .compare(panes[0].activeTab.url, dualPane ? panes[1].activeTab.url : otherTab.url)
    }

    func openFindDuplicates() { sheet = .duplicates(activeTab.url) }
    func openDirectoryListing() { sheet = .directoryListing(activeTab.url) }

    private func openDebugSheet(_ name: String) {
        switch name {
        case "batchRename": openBatchRename()
        case "compare": openCompare()
        case "duplicates": openFindDuplicates()
        case "listing": openDirectoryListing()
        case "goto": sheet = .goToFolder
        case "rename": if let u = selectedURLs.first ?? activeTab.displayed.first?.url { sheet = .rename(u) }
        default: break
        }
    }
}

/// Command-line options (used for scripting and screenshots): `--path`, `--path2`, `--view`,
/// `--dual`/`--single`, `--vertical`, `--bottom <module>`, `--right <module>`, `--sheet <tool>`.
struct LaunchOptions {
    var path: URL?
    var secondPath: URL?
    var viewMode: ViewMode?
    var dual: Bool?
    var vertical = false
    var bottomModule: ShelfModule?
    var rightModule: ShelfModule?
    var sheet: String?
    var sidebarModule: ShelfModule?
    var select: String?
    var edit = false
    var expand: [String] = []

    @MainActor private static var consumed = false

    /// Launched with developer flags (`--path`, `--snapshot`, `--selftest`…).
    /// `--snapshot`/`--delay`/`--dump-menu` only observe, so they still restore the saved session.
    static let isDebugLaunch = CommandLine.arguments.dropFirst().contains {
        $0.hasPrefix("--") && !["--snapshot", "--delay", "--dump-menu"].contains($0)
    }

    /// Only the first window picks the options up.
    @MainActor
    static func consume() -> LaunchOptions? {
        guard !consumed else { return nil }
        consumed = true
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        var o = LaunchOptions()
        o.path = value("--path").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        o.secondPath = value("--path2").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        o.viewMode = value("--view").flatMap(ViewMode.init(rawValue:))
        if args.contains("--dual") { o.dual = true }
        if args.contains("--single") { o.dual = false }
        o.vertical = args.contains("--vertical")
        o.bottomModule = value("--bottom").flatMap(ShelfModule.init(rawValue:))
        o.rightModule = value("--right").flatMap(ShelfModule.init(rawValue:))
        o.sheet = value("--sheet")
        o.sidebarModule = value("--sidebar").flatMap(ShelfModule.init(rawValue:))
        o.select = value("--select")
        o.edit = args.contains("--edit")
        o.expand = value("--expand")?.split(separator: ",").map(String.init) ?? []
        return o
    }
}
