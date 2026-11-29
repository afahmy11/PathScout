import AppKit
import SwiftUI

struct SidebarView: View {
    @Bindable var model: WindowModel
    private let store = PlacesStore.shared
    @AppStorage("sidebar.favoritesExpanded") private var favoritesExpanded = true
    @AppStorage("sidebar.devicesExpanded") private var devicesExpanded = true
    @AppStorage("sidebar.recentsExpanded") private var recentsExpanded = true

    var body: some View {
        VStack(spacing: 0) {
            places
            if model.sidebarModule != nil {
                SplitHandle(axis: .vertical, size: $model.sidebarModuleHeight, range: 120...800)
                ShelfSlot(
                    model: model,
                    module: Binding(get: { model.sidebarModule ?? .preview }, set: { model.sidebarModule = $0 }),
                    placement: .sidebar
                )
                .frame(height: model.sidebarModuleHeight)
            }
        }
    }

    private var places: some View {
        List(selection: Binding<URL?>(
            get: { model.activeTab.url },
            set: { if let u = $0 { model.activeTab.navigate(to: u) } })
        ) {
            Section(isExpanded: $favoritesExpanded) {
                ForEach(store.favorites, id: \.self) { url in
                    SidebarRow(url: url)
                        .tag(url)
                        .contextMenu {
                            Button("Open in New Tab") { model.activePane.addTab(url: url) }
                            Button("Open in Other Pane") { model.openInOtherPane(url) }
                            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            Divider()
                            Button("Remove from Sidebar") { store.removeFavorite(url) }
                        }
                }
                .onMove { store.favorites.move(fromOffsets: $0, toOffset: $1) }
            } header: {
                Text("Favorites")
            }

            Section(isExpanded: $devicesExpanded) {
                ForEach(store.volumes, id: \.self) { url in
                    SidebarRow(url: url, detail: freeSpace(url))
                        .tag(url)
                        .contextMenu {
                            Button("Open in New Tab") { model.activePane.addTab(url: url) }
                            if url.path != "/" {
                                Button("Eject") { eject(url) }
                            }
                        }
                }
            } header: {
                Text("Devices")
            }

            if !store.recents.isEmpty {
                Section(isExpanded: $recentsExpanded) {
                    ForEach(store.recents.prefix(8), id: \.self) { url in
                        SidebarRow(url: url)
                            .contentShape(Rectangle())
                            .onTapGesture { model.activeTab.navigate(to: url) }
                            .help(url.tildePath)
                    }
                } header: {
                    Text("Recent Folders")
                }
            }
        }
        .listStyle(.sidebar)
        // Path Finder's sidebar: small rows, grey monochrome icons.
        .environment(\.sidebarRowSize, .small)
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.map(\.normalizedFileURL).filter(dirExists)
            folders.forEach(store.addFavorite)
            return !folders.isEmpty
        }
    }

    private func freeSpace(_ url: URL) -> String? {
        guard let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else { return nil }
        if let free = v.volumeAvailableCapacityForImportantUsage { return Fmt.size(free) + " free" }
        if let free = v.volumeAvailableCapacity { return Fmt.size(Int64(free)) + " free" }
        return nil
    }

    private func eject(_ url: URL) {
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
        } catch {
            model.alertMessage = error.localizedDescription
        }
    }
}

struct SidebarRow: View {
    let url: URL
    var detail: String?

    var body: some View {
        Label {
            HStack {
                Text(url.displayName).lineLimit(1)
                if let detail {
                    Spacer()
                    Text(detail).font(.caption2).foregroundStyle(.tertiary)
                }
            }
        } icon: {
            // Path Finder's sidebar uses monochrome glyphs ("color icons" off).
            Image(systemName: Icons.sidebarSymbol(for: url))
                .foregroundStyle(.secondary)
        }
    }
}

struct BookmarksBar: View {
    let model: WindowModel
    private let store = PlacesStore.shared

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(store.bookmarks, id: \.self) { url in
                        Button { model.open([url]) } label: {
                            HStack(spacing: 4) {
                                Image(nsImage: Icons.icon(url)).resizable().frame(width: 14, height: 14)
                                Text(url.displayName).lineLimit(1)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(BookmarkButtonStyle())
                        .help(url.tildePath)
                        .contextMenu {
                            Button("Open in New Tab") { model.openInNewTab([url]) }
                            Button("Open in Other Pane") { model.openInOtherPane(url) }
                            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            Divider()
                            Button("Remove Bookmark") { store.removeBookmark(url) }
                        }
                        .dropDestination(for: URL.self) { urls, _ in
                            dirExists(url) ? model.handleDrop(urls, into: url) : false
                        }
                    }
                }
                .padding(.horizontal, 6)
            }
            Button { model.addBookmark([model.activeTab.url]) } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.borderless)
            .help("Bookmark the current folder")
            .padding(.trailing, 8)
        }
        .font(.system(size: 12))
        .frame(height: 26)
        .background(.bar)
        .dropDestination(for: URL.self) { urls, _ in
            urls.map(\.normalizedFileURL).forEach(store.addBookmark)
            return !urls.isEmpty
        }
    }
}

struct BookmarkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverHighlight(pressed: configuration.isPressed) { configuration.label }
    }
}

/// Rounded hover/pressed highlight used by flat buttons (bookmarks, tabs).
struct HoverHighlight<Content: View>: View {
    var pressed = false
    @ViewBuilder var content: () -> Content
    @State private var hovering = false

    var body: some View {
        content()
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.primary.opacity(pressed ? 0.16 : (hovering ? 0.08 : 0)))
            )
            .onHover { hovering = $0 }
    }
}
