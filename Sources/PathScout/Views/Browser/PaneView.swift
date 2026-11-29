import AppKit
import SwiftUI

struct PaneView: View {
    let model: WindowModel
    let index: Int

    private var pane: PaneModel { model.panes[index] }
    private var isActive: Bool { !model.dualPane || model.activePaneIndex == index }

    var body: some View {
        let tab = pane.activeTab
        VStack(spacing: 0) {
            TabStrip(model: model, pane: pane, isActive: isActive)
            Divider()
            PathBar(model: model, tab: tab, isActive: isActive)
            Divider()
            BrowserContent(model: model, tab: tab, paneIndex: index)
                .id(tab.id)
            Divider()
            StatusBar(model: model, tab: tab)
        }
        .overlay(alignment: .top) {
            if model.dualPane && isActive {
                Rectangle().fill(Color.accentColor).frame(height: 2)
            }
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { model.paneFrames[index] = geo.frame(in: .global) }
                    .onChange(of: geo.frame(in: .global)) { _, frame in model.paneFrames[index] = frame }
            }
        )
        .clipped()
    }
}

// MARK: - Tabs

struct TabStrip: View {
    let model: WindowModel
    let pane: PaneModel
    let isActive: Bool

    var body: some View {
        HStack(spacing: 2) {
            ForEach(pane.tabs) { tab in
                TabButton(
                    title: tab.title,
                    url: tab.url,
                    selected: tab.id == pane.selectedTabID,
                    closable: pane.tabs.count > 1,
                    select: { pane.selectedTabID = tab.id },
                    close: { pane.closeTab(tab.id) }
                )
                .contextMenu {
                    Button("New Tab") { pane.addTab() }
                    Button("Close Tab") { pane.closeTab(tab.id) }.disabled(pane.tabs.count < 2)
                    Button("Close Other Tabs") {
                        pane.selectedTabID = tab.id
                        pane.closeOtherTabs()
                    }
                    .disabled(pane.tabs.count < 2)
                }
                // Drag a tab to reorder it, or onto the other pane's tabs to move it there.
                .onDrag {
                    model.draggedTabID = tab.id
                    return NSItemProvider(object: "pathscout-tab:\(tab.id.uuidString)" as NSString)
                }
                .onDrop(of: [.plainText, .fileURL], delegate: TabDropDelegate(model: model, pane: pane, target: tab))
            }
            Button { pane.addTab() } label: {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 18)
            }
            .buttonStyle(.borderless)
            .help("New Tab")
            // Dropping a tab on the empty part of the strip moves it to the end.
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onDrop(of: [.plainText], delegate: TabDropDelegate(model: model, pane: pane, target: nil))
        }
        .padding(.horizontal, 4)
        .frame(height: 24)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// Drops on a tab: tab drags reorder (live within a pane, on drop across panes); file drags
/// move/copy into that tab's folder.
struct TabDropDelegate: DropDelegate {
    let model: WindowModel
    let pane: PaneModel
    /// The tab under the pointer; nil for the empty end of the tab strip.
    let target: BrowserTab?

    private func isTabDrag(_ info: DropInfo) -> Bool {
        model.draggedTabID != nil && info.hasItemsConforming(to: [.plainText]) && !info.hasItemsConforming(to: [.fileURL])
    }

    func validateDrop(info: DropInfo) -> Bool {
        isTabDrag(info) || (target != nil && info.hasItemsConforming(to: [.fileURL]))
    }

    func dropEntered(info: DropInfo) {
        guard isTabDrag(info), let id = model.draggedTabID, let target, target.id != id,
              pane.tabs.contains(where: { $0.id == id }) else { return }
        withAnimation(.easeOut(duration: 0.15)) { model.moveTab(id, to: pane, at: target.id) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if isTabDrag(info) { return DropProposal(operation: .move) }
        return DropProposal(operation: NSEvent.modifierFlags.contains(.option) ? .copy : .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        if isTabDrag(info), let id = model.draggedTabID {
            model.draggedTabID = nil
            if !pane.tabs.contains(where: { $0.id == id }) || target == nil {
                withAnimation(.easeOut(duration: 0.15)) { model.moveTab(id, to: pane, at: target?.id) }
            }
            return true
        }
        guard let target else { return false }
        let providers = info.itemProviders(for: [.fileURL])
        guard !providers.isEmpty else { return false }
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { lock.lock(); urls.append(url); lock.unlock() }
                group.leave()
            }
        }
        let folder = target.url
        group.notify(queue: .main) {
            MainActor.assumeIsolated { _ = model.handleDrop(urls, into: folder) }
        }
        return true
    }
}

struct TabButton: View {
    let title: String
    let url: URL
    let selected: Bool
    let closable: Bool
    let select: () -> Void
    let close: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            if closable {
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.borderless)
                .opacity(hovering ? 1 : 0)
            }
            Image(nsImage: Icons.icon(url)).resizable().frame(width: 14, height: 14)
            Text(title).lineLimit(1).truncationMode(.middle)
        }
        .font(.system(size: 12, weight: selected ? .medium : .regular))
        .foregroundStyle(selected ? .primary : .secondary)
        .padding(.horizontal, 8)
        .frame(minWidth: 80, maxWidth: 220, minHeight: 19)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(selected ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(hovering ? 0.06 : 0))
                .shadow(color: .black.opacity(selected ? 0.12 : 0), radius: 0.5, y: 0.5)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { hovering = $0 }
        .help(url.tildePath)
    }
}

// MARK: - Path navigator

struct PathBar: View {
    let model: WindowModel
    @Bindable var tab: BrowserTab
    let isActive: Bool
    @State private var editing = false
    @State private var text = ""
    @FocusState private var pathFocused: Bool
    @FocusState private var filterFocused: Bool

    private var components: [URL] {
        var result = [URL(fileURLWithPath: "/", isDirectory: true)]
        var path = ""
        for part in tab.url.path.split(separator: "/") {
            path += "/" + part
            result.append(URL(fileURLWithPath: path, isDirectory: true))
        }
        // Paths on other volumes start at the volume, like the Finder.
        if result.count > 2, result[1].path == "/Volumes" { result.removeFirst(2) }
        return result
    }

    var body: some View {
        HStack(spacing: 6) {
            if editing {
                TextField("Path", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .focused($pathFocused)
                    .onSubmit(commitEdit)
                    .onExitCommand { editing = false }
                    .onChange(of: pathFocused) { _, focused in if !focused { editing = false } }
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(Array(components.enumerated()), id: \.offset) { i, url in
                                PathSegment(
                                    url: url,
                                    isLast: i == components.count - 1,
                                    go: { tab.navigate(to: url) },
                                    showMenu: {
                                        FolderMenu.popUp(for: url, includeHidden: tab.showHidden) { tab.navigate(to: $0) }
                                    }
                                )
                                .dropDestination(for: URL.self) { urls, _ in model.handleDrop(urls, into: url) }
                                .id(i)
                            }
                        }
                    }
                    .onAppear { proxy.scrollTo(components.count - 1, anchor: .trailing) }
                    .onChange(of: tab.url) { _, _ in proxy.scrollTo(components.count - 1, anchor: .trailing) }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2, perform: beginEdit)

                Button(action: beginEdit) { Image(systemName: "pencil.line") }
                    .buttonStyle(.borderless)
                    .help("Edit Path (or double-click the path)")
            }

            HStack(spacing: 4) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .foregroundStyle(tab.filter.isEmpty ? .secondary : Color.accentColor)
                TextField("Filter", text: $tab.filter)
                    .textFieldStyle(.plain)
                    .focused($filterFocused)
                    .onExitCommand { tab.filter = "" }
                if !tab.filter.isEmpty {
                    Button { tab.filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12)))
            .frame(width: 160)
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(.bar)
        .onChange(of: model.filterFocusRequest) { _, _ in if isActive { filterFocused = true } }
    }

    private func beginEdit() {
        text = tab.url.tildePath
        editing = true
        DispatchQueue.main.async { pathFocused = true }
    }

    private func commitEdit() {
        let target = expandPath(text, relativeTo: tab.url)
        if dirExists(target) {
            tab.navigate(to: target)
        } else if itemExists(target) {
            tab.navigate(to: target.deletingLastPathComponent(), select: target)
        } else {
            NSSound.beep()
            return
        }
        editing = false
    }
}

struct PathSegment: View {
    let url: URL
    let isLast: Bool
    let go: () -> Void
    let showMenu: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: go) {
                HStack(spacing: 4) {
                    Image(nsImage: Icons.icon(url)).resizable().frame(width: 14, height: 14)
                    Text(url.displayName)
                        .lineLimit(1)
                        .fontWeight(isLast ? .semibold : .regular)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(BookmarkButtonStyle())
            Button(action: showMenu) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 14, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(BookmarkButtonStyle())
            .help("Show sub-folders")
        }
        .font(.system(size: 12))
    }
}

// MARK: - Status bar

/// Path Finder-style status bar: "1 of 77 selected, 221.1 GB available, 773.5 GB used", centred.
struct StatusBar: View {
    let model: WindowModel
    @Bindable var tab: BrowserTab
    @State private var space = ""

    private var summary: String {
        let total = tab.displayed.count
        let selected = tab.selection.count
        var s = selected > 0 ? "\(selected) of \(total) selected" : (total == 1 ? "1 item" : "\(total) items")
        let bytes = tab.selectedItems.filter { !$0.isBrowsable }.reduce(Int64(0)) { $0 + $1.size }
        if bytes > 0 { s += " (\(Fmt.size(bytes)))" }
        if !space.isEmpty { s += ", " + space }
        return s
    }

    var body: some View {
        ZStack {
            Text(summary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, tab.viewMode == .icons ? 150 : 24)
            HStack(spacing: 6) {
                if tab.isLoading { ProgressView().controlSize(.mini) }
                if let busy = model.busyMessage {
                    ProgressView().controlSize(.mini)
                    Text(busy).lineLimit(1)
                }
                Spacer()
                if tab.viewMode == .icons {
                    Image(systemName: "photo").imageScale(.small)
                    Slider(value: $tab.iconSize, in: 32...192)
                        .controlSize(.mini)
                        .frame(width: 90)
                    Image(systemName: "photo").imageScale(.large)
                }
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(.bar)
        .task(id: "\(tab.url.path)#\(tab.reloadCounter)") {
            let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
            guard let v = try? tab.url.listingURL.resourceValues(forKeys: keys) else { space = ""; return }
            let free = v.volumeAvailableCapacityForImportantUsage
            var parts: [String] = []
            if let free { parts.append(Fmt.size(free) + " available") }
            if let free, let total = v.volumeTotalCapacity { parts.append(Fmt.size(Int64(total) - free) + " used") }
            space = parts.joined(separator: ", ")
        }
    }
}

// MARK: - Content

struct BrowserContent: View {
    let model: WindowModel
    @Bindable var tab: BrowserTab
    let paneIndex: Int

    var body: some View {
        Group {
            if let error = tab.loadError {
                ContentUnavailableView {
                    Label("Can't Open “\(tab.title)”", systemImage: "lock.trianglebadge.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Go Back") { tab.goBack() }.disabled(tab.backStack.isEmpty)
                    Button("Open Privacy Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                    }
                }
            } else {
                switch tab.viewMode {
                case .list: ListBrowser(model: model, tab: tab)
                case .icons: IconBrowser(model: model, tab: tab)
                case .columns: ColumnBrowser(model: model, tab: tab)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: tab.selection) { _, selection in
            if !selection.isEmpty { model.activate(pane: paneIndex) }
        }
    }
}
