import AppKit
import SwiftUI

// MARK: - List view

struct ListBrowser: View {
    let model: WindowModel
    @Bindable var tab: BrowserTab
    @State private var columns = ListColumnsStore.load()

    var body: some View {
        Table(of: FileItem.self, selection: $tab.selection, sortOrder: $tab.sortOrder, columnCustomization: $columns) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { item in
                OutlineNameCell(
                    item: item,
                    expanded: tab.isExpanded(item),
                    dimmed: item.isHidden || model.cutURLs.contains(item.url),
                    toggle: { tab.toggleExpanded(item) },
                    renaming: tab.renamingURL == item.url,
                    commitRename: { model.commitInlineRename(item.url, in: tab, to: $0) },
                    cancelRename: { model.cancelInlineRename(in: tab) })
                .compactRow()
            }
            .width(min: 160, ideal: 300)
            .customizationID("name")
            .disabledCustomizationBehavior(.visibility)

            TableColumn("Date Modified", value: \.modified) { item in
                CellText(Fmt.listDate(item.modified)).compactRow()
            }
            .width(min: 110, ideal: 146)
            .customizationID("modified")

            TableColumn("Kind", value: \.kind, comparator: .localizedStandard) { item in
                CellText(item.kind).compactRow()
            }
            .width(min: 80, ideal: 160)
            .customizationID("kind")

            TableColumn("Size", value: \.sortSize) { item in
                CellText(sizeText(item))
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .compactRow()
            }
            .width(min: 60, ideal: 101)
            .customizationID("size")

            TableColumn("Date Created", value: \.created) { item in
                CellText(Fmt.listDate(item.created)).compactRow()
            }
            .width(min: 110, ideal: 160)
            .customizationID("created")
            .defaultVisibility(.hidden)
        } rows: {
            ForEach(tab.listRows) { item in
                TableRow(item)
                    .itemProvider { Self.dragProvider(item.url) }
                    .dropDestination(for: URL.self) { urls in
                        // File drags are handled by OutlineDropHook before this; handleDrop also maps
                        // any temporary copy SwiftUI hands over back to the original.
                        _ = model.handleDrop(urls, into: item.expandable ? item.browseURL : item.url.deletingLastPathComponent())
                    }
            }
        }
        .contextMenu(forSelectionType: URL.self) { urls in
            FileContextMenu(model: model, tab: tab, urls: tab.ordered(urls))
        } primaryAction: { urls in
            model.open(tab.ordered(urls))
        }
        .onKeyPress(.space) {
            model.quickLook()
            return .handled
        }
        .onKeyPress(.return) {
            model.beginRename()
            return .handled
        }
        .onKeyPress(.rightArrow) {
            // → expands the selected folders (like Finder / Path Finder).
            let rows = tab.selectedItems.filter(\.expandable)
            guard !rows.isEmpty else { return .ignored }
            rows.forEach(tab.expand)
            return .handled
        }
        .onKeyPress(.leftArrow) {
            // ← collapses selected folders, or jumps from a child row up to its parent row.
            let selected = tab.selectedItems
            guard !selected.isEmpty else { return .ignored }
            var handled = false
            for item in selected where tab.isExpanded(item) {
                tab.collapse(item)
                handled = true
            }
            if !handled, selected.count == 1, let row = selected.first, row.depth > 0,
               let index = tab.listRows.firstIndex(where: { $0.url == row.url }),
               let parent = tab.listRows[..<index].last(where: { $0.depth == row.depth - 1 }) {
                tab.selection = [parent.url]
                handled = true
            }
            return handled ? .handled : .ignored
        }
        .filePasteboardCommands(model: model, tab: tab)
        // Path Finder's compact list rows (about 18 pt instead of macOS 26's 24–26 pt).
        .environment(\.defaultMinListRowHeight, 18)
        .background(OutlineDropFixer(
            targetForRow: { row in
                let rows = tab.listRows
                guard rows.indices.contains(row) else { return nil }
                let item = rows[row]
                return item.expandable
                    ? ListDropTarget(folder: item.browseURL, highlightsRow: true)
                    : ListDropTarget(folder: item.url.deletingLastPathComponent(), highlightsRow: false)
            },
            currentFolder: { tab.url },
            perform: { urls, folder in model.handleDrop(urls, into: folder) }))
        // Clicking the name of the (only) selected row renames it in place, like Finder.
        .background(OutlineClickToRename(
            nameOffset: { row in
                let rows = tab.listRows
                return rows.indices.contains(row) ? CGFloat(rows[row].depth) * 18 + 40 : 40
            },
            onRename: { row in
                let rows = tab.listRows
                guard rows.indices.contains(row), tab.renamingURL == nil else { return }
                model.beginInlineRename(rows[row].url, in: tab)
            }))
        .onChange(of: tab.selection) { _, selection in
            // Selecting something else ends an in-place rename (the field commits as it loses focus).
            if let renaming = tab.renamingURL, selection != [renaming] { tab.renamingURL = nil }
        }
        .onChange(of: columns) { _, value in ListColumnsStore.save(value) }
        .onReceive(NotificationCenter.default.publisher(for: ListColumnsStore.resetNotification)) { _ in
            columns = TableColumnCustomization<FileItem>()
        }
    }

    /// Drags carry a plain file reference (not a file promise), so Finder and the other pane move
    /// or copy the real file instead of receiving a promised copy.
    static func dragProvider(_ url: URL) -> NSItemProvider {
        InternalDrag.note([url])
        let provider = NSItemProvider(object: url as NSURL)
        provider.suggestedName = url.lastPathComponent
        return provider
    }

    private func sizeText(_ item: FileItem) -> String {
        if item.isBrowsable {
            return tab.folderSizes[item.url].map(Fmt.size) ?? "--"
        }
        return Fmt.size(item.size)
    }
}

/// List row name: indentation per outline level, a disclosure triangle for folders and folder
/// aliases, bold folder names and italic alias/symlink names (Path Finder's list style).
struct OutlineNameCell: View {
    let item: FileItem
    let expanded: Bool
    let dimmed: Bool
    let toggle: () -> Void
    var renaming = false
    var commitRename: (String) -> Void = { _ in }
    var cancelRename: () -> Void = {}

    var body: some View {
        HStack(spacing: 4) {
            Color.clear.frame(width: CGFloat(item.depth) * 18, height: 1)
            if item.expandable {
                Button(action: toggle) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .animation(.easeOut(duration: 0.12), value: expanded)
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(expanded ? "Collapse" : "Expand")
            } else {
                Color.clear.frame(width: 14, height: 1)
            }
            // Folder aliases show the original folder's icon with an alias arrow, like Finder.
            Image(nsImage: Icons.icon(item.aliasTargetIsFolder ? (item.aliasTarget ?? item.url) : item.url))
                .resizable()
                .frame(width: 16, height: 16)
                .overlay(alignment: .bottomLeading) {
                    if item.aliasTargetIsFolder {
                        Image(systemName: "arrow.up.forward.square.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.black, .white)
                            .offset(x: -1, y: 1)
                    }
                }
            if renaming {
                InlineRenameField(item: item, onCommit: commitRename, onCancel: cancelRename)
            } else {
                Text(item.name)
                    .font(nameFont)
                    .lineLimit(1)
                    .truncationMode(.middle)
                TagDots(tags: item.tags)
            }
        }
        .opacity(dimmed ? 0.5 : 1)
    }

    private var nameFont: Font {
        let base = Font.system(size: 13, weight: item.expandable ? .bold : .regular)
        return item.isAlias || item.isSymlink ? base.italic() : base
    }
}

extension View {
    /// Cancels the extra vertical padding macOS 26 gives table rows, for Path Finder's 18 pt rows.
    func compactRow() -> some View { padding(.vertical, -3) }
}

/// Plain cell text (Path Finder draws dates, kinds and sizes in the normal text colour).
struct CellText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).lineLimit(1)
    }
}

struct SecondaryText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).foregroundStyle(.secondary).lineLimit(1)
    }
}

// MARK: - Icon view

struct IconBrowser: View {
    let model: WindowModel
    @Bindable var tab: BrowserTab
    @State private var anchor: URL?

    var body: some View {
        let size = tab.iconSize
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: size + 40, maximum: size + 64), spacing: 6)], spacing: 10) {
                ForEach(tab.displayed) { item in
                    IconCell(
                        item: item,
                        size: size,
                        selected: tab.selection.contains(item.url),
                        dimmed: item.isHidden || model.cutURLs.contains(item.url)
                    )
                    .onTapGesture { click(item) }
                    .onDrag { ListBrowser.dragProvider(item.url) }
                    .fileDrop { urls in
                        model.handleDrop(urls, into: item.expandable ? item.browseURL : tab.url)
                    }
                    .contextMenu {
                        FileContextMenu(model: model, tab: tab, urls: tab.selection.contains(item.url) ? tab.selectedURLs : [item.url])
                    }
                }
            }
            .padding(14)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .contentShape(Rectangle())
        .onTapGesture { tab.selection = [] }
        .contextMenu { FileContextMenu(model: model, tab: tab, urls: []) }
        .fileDrop { urls in model.handleDrop(urls, into: tab.url) }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.space) {
            model.quickLook()
            return .handled
        }
        .onKeyPress(.return) {
            model.beginRename()
            return .handled
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            moveSelection(press.key)
            return .handled
        }
        .filePasteboardCommands(model: model, tab: tab)
    }

    private func click(_ item: FileItem) {
        if (NSApp.currentEvent?.clickCount ?? 1) >= 2 {
            model.open([item.url])
            return
        }
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if tab.selection.contains(item.url) { tab.selection.remove(item.url) } else { tab.selection.insert(item.url) }
            anchor = item.url
        } else if flags.contains(.shift), let anchor,
                  let a = tab.displayed.firstIndex(where: { $0.url == anchor }),
                  let b = tab.displayed.firstIndex(where: { $0.url == item.url }) {
            tab.selection = Set(tab.displayed[min(a, b)...max(a, b)].map(\.url))
        } else {
            tab.selection = [item.url]
            anchor = item.url
        }
    }

    /// Arrow keys move through the grid. The column count is estimated from the pane width.
    private func moveSelection(_ key: KeyEquivalent) {
        let list = tab.displayed
        guard !list.isEmpty else { return }
        let current = list.firstIndex { tab.selection.contains($0.url) } ?? -1
        let width = model.paneFrames[model.dualPane ? model.activePaneIndex : 0]?.width ?? 800
        let perRow = max(1, Int((width - 28) / (tab.iconSize + 46)))
        var next = current
        switch key {
        case .leftArrow: next = current - 1
        case .rightArrow: next = current + 1
        case .upArrow: next = current - perRow
        case .downArrow: next = current < 0 ? 0 : current + perRow
        default: break
        }
        next = min(max(next, 0), list.count - 1)
        tab.selection = [list[next].url]
        anchor = list[next].url
    }
}

struct IconCell: View {
    let item: FileItem
    let size: Double
    let selected: Bool
    let dimmed: Bool

    var body: some View {
        VStack(spacing: 4) {
            ThumbnailView(url: item.url, size: size, useThumbnail: !item.isDirectory)
                .padding(5)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(selected ? Color.secondary.opacity(0.22) : .clear)
                )
            HStack(spacing: 3) {
                TagDots(tags: item.tags)
                Text(item.name)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
            }
            .font(.system(size: 11))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(selected ? Color.accentColor : .clear)
            )
            .foregroundStyle(selected ? Color.white : Color.primary)
        }
        .frame(width: size + 40)
        .opacity(dimmed ? 0.5 : 1)
        .contentShape(Rectangle())
        .help(item.name)
    }
}

// MARK: - Column view

struct ColumnBrowser: View {
    let model: WindowModel
    @Bindable var tab: BrowserTab

    private var columns: [URL] { [tab.url] + tab.columnTrail }

    /// The selected file (not folder) shown in the preview column.
    private var selectedFile: URL? {
        guard tab.selection.count == 1, let s = tab.selection.first,
              !tab.columnTrail.contains(where: { $0.path == s.path }) else { return nil }
        return s
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(columns.enumerated()), id: \.element) { index, dir in
                        ColumnList(model: model, tab: tab, dir: dir, index: index, selected: selected(in: index))
                            .frame(width: 240)
                            .id(dir)
                        Divider()
                    }
                    if let file = selectedFile {
                        ColumnPreview(url: file)
                            .frame(width: 280)
                            .id("preview")
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .onChange(of: tab.columnTrail) { _, _ in
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(columns.last, anchor: .trailing) }
            }
            .onChange(of: selectedFile) { _, file in
                if file != nil { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("preview", anchor: .trailing) } }
            }
        }
        .onKeyPress(.space) {
            model.quickLook()
            return .handled
        }
        .filePasteboardCommands(model: model, tab: tab)
    }

    private func selected(in index: Int) -> URL? {
        if index < tab.columnTrail.count { return tab.columnTrail[index] }
        if index == tab.columnTrail.count { return selectedFile }
        return nil
    }
}

struct ColumnList: View {
    let model: WindowModel
    let tab: BrowserTab
    let dir: URL
    let index: Int
    let selected: URL?
    @State private var loaded: [FileItem] = []

    private var items: [FileItem] { index == 0 ? tab.displayed : loaded }

    var body: some View {
        List(selection: Binding<URL?>(
            get: { selected.flatMap { s in items.first { $0.url.path == s.path || ($0.aliasTargetIsFolder && $0.browseURL.path == s.path) }?.url } },
            set: { url in
                if let url, let item = items.first(where: { $0.url == url }) { select(item) }
            })
        ) {
            ForEach(items) { item in
                HStack(spacing: 6) {
                    Image(nsImage: Icons.icon(item.url)).resizable().frame(width: 16, height: 16)
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    TagDots(tags: item.tags)
                    if item.expandable {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .opacity(item.isHidden || model.cutURLs.contains(item.url) ? 0.5 : 1)
                .tag(item.url)
                .onDrag { ListBrowser.dragProvider(item.url) }
            }
        }
        .listStyle(.plain)
        .contextMenu(forSelectionType: URL.self) { urls in
            FileContextMenu(model: model, tab: tab, urls: Array(urls).sorted { $0.path < $1.path }, directory: dir)
        } primaryAction: { urls in
            model.open(Array(urls))
        }
        .fileDrop { urls in model.handleDrop(urls, into: dir) }
        .task(id: "\(dir.path)#\(tab.showHidden)#\(tab.reloadCounter)") {
            guard index > 0 else { return }
            loaded = await DirectoryLoader.loadSorted(dir, showHidden: tab.showHidden, foldersFirst: Prefs.d.bool(forKey: Prefs.foldersFirst))
        }
    }

    private func select(_ item: FileItem) {
        var trail = Array(tab.columnTrail.prefix(index))
        if item.expandable { trail.append(item.browseURL) }
        if trail != tab.columnTrail { tab.columnTrail = trail }
        // A folder alias selects its original, which is the folder the next column shows.
        tab.selection = [item.aliasTargetIsFolder ? item.browseURL : item.url]
    }
}

struct ColumnPreview: View {
    let url: URL
    @State private var item: FileItem?

    var body: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 20)
            ThumbnailView(url: url, size: 150)
            Text(url.lastPathComponent)
                .font(.headline)
                .multilineTextAlignment(.center)
                .lineLimit(3)
            if let item {
                Text(item.kind).foregroundStyle(.secondary)
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                    GridRow {
                        Text("Size").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        Text(Fmt.size(item.size))
                    }
                    GridRow {
                        Text("Created").foregroundStyle(.secondary)
                        Text(Fmt.date(item.created))
                    }
                    GridRow {
                        Text("Modified").foregroundStyle(.secondary)
                        Text(Fmt.date(item.modified))
                    }
                }
                .font(.system(size: 11))
            }
            Spacer()
        }
        .padding()
        .task(id: url) { item = FileItem(url: url) }
    }
}
