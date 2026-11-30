import AppKit
import QuickLookThumbnailing
import SwiftUI

struct TagDots: View {
    let tags: [String]

    var body: some View {
        if !tags.isEmpty {
            HStack(spacing: -3) {
                ForEach(tags.prefix(4), id: \.self) { tag in
                    Circle()
                        .fill(TagColor.color(forTag: tag))
                        .overlay(Circle().stroke(Color(nsColor: .textBackgroundColor), lineWidth: 1))
                        .frame(width: 9, height: 9)
                }
            }
        }
    }
}

struct NameCell: View {
    let item: FileItem
    var dimmed = false

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: Icons.icon(item.url))
                .resizable()
                .frame(width: 16, height: 16)
            Text(item.name)
                .lineLimit(1)
                .truncationMode(.middle)
            if item.isSymlink || item.isAlias {
                Image(systemName: "arrow.uturn.right.circle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            TagDots(tags: item.tags)
        }
        .opacity(dimmed ? 0.5 : 1)
    }
}

enum Thumbnails {
    static func thumbnail(for url: URL, size: CGFloat) async -> NSImage? {
        let scale = await MainActor.run { NSScreen.main?.backingScaleFactor ?? 2 }
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: size, height: size), scale: scale, representationTypes: .thumbnail)
        do {
            return try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
        } catch {
            return nil
        }
    }
}

/// File icon that upgrades to a Quick Look thumbnail when one exists.
struct ThumbnailView: View {
    let url: URL
    let size: CGFloat
    var useThumbnail = true
    @State private var thumbnail: NSImage?

    var body: some View {
        Image(nsImage: thumbnail ?? Icons.icon(url))
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .shadow(color: thumbnail == nil ? .clear : .black.opacity(0.2), radius: 1.5, y: 1)
            .task(id: "\(url.path)#\(Int(size))") {
                guard useThumbnail else { thumbnail = nil; return }
                thumbnail = await Thumbnails.thumbnail(for: url, size: size)
            }
    }
}

/// Wires the system Copy / Cut / Paste commands to file operations.
struct FilePasteboardCommands: ViewModifier {
    let model: WindowModel
    let tab: BrowserTab

    func body(content: Content) -> some View {
        content
            .onCopyCommand { model.pasteboardProviders(cut: false) }
            .onCutCommand { model.pasteboardProviders(cut: true) }
            .onPasteCommand(of: [.fileURL]) { _ in model.paste(into: tab.workingDirectory) }
    }
}

extension View {
    func filePasteboardCommands(model: WindowModel, tab: BrowserTab) -> some View {
        modifier(FilePasteboardCommands(model: model, tab: tab))
    }
}

// MARK: - Context menu

struct FileContextMenu: View {
    let model: WindowModel
    let tab: BrowserTab
    let urls: [URL]
    /// Folder the background menu acts on (column view passes the column's folder).
    var directory: URL?

    var body: some View {
        if urls.isEmpty { backgroundMenu } else { itemMenu }
    }

    @ViewBuilder private var backgroundMenu: some View {
        let dir = directory ?? tab.url
        Button("New Folder…") { model.sheet = .newFolder(dir) }
        Button("New File…") { model.sheet = .newFile(dir) }
        Divider()
        Button("Paste") { model.paste(into: dir) }
            .disabled(!model.canPaste)
        Divider()
        Button("Get Info") { model.showInfo() }
        Button("Open in Terminal") { model.openInTerminal(dir) }
        Button("Directory Listing…") { model.sheet = .directoryListing(dir) }
        Button("Find Duplicates…") { model.sheet = .duplicates(dir) }
        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([dir]) }
        ShareLink(items: [dir]) { Label("Share", systemImage: "square.and.arrow.up") }
        ServicesMenu(model: model, urls: [dir])
        Divider()
        Menu("View As") {
            ForEach(ViewMode.allCases) { mode in
                Button(mode.title) { tab.viewMode = mode }
            }
        }
        Toggle("Show Hidden Files", isOn: Binding(get: { tab.showHidden }, set: { model.setShowHidden($0) }))
        Button("Add to Sidebar") { PlacesStore.shared.addFavorite(dir) }
    }

    @ViewBuilder private var itemMenu: some View {
        let first = urls[0]
        let single = urls.count == 1
        let folder = single && isBrowsableFolder(first)

        Button("Open") { model.open(urls) }
        OpenWithMenu(model: model, urls: urls)
        if folder {
            Button("Open in New Tab") { model.openInNewTab(urls) }
            Button("Browse in Other Pane") { model.openInOtherPane(first) }
        }
        if single && !folder && FileContent.kind(of: first) == .text {
            Button("Edit Text") { model.beginEditing(first) }
        }
        Button("Quick Look") { model.quickLook(urls) }
        // macOS sharing services (AirDrop, Mail, Messages, Notes…) as a Share submenu, like Finder.
        ShareLink(items: urls) { Label("Share", systemImage: "square.and.arrow.up") }
        Divider()

        Button("Get Info") { model.showInfo() }
        if single {
            Button("Rename…") { model.sheet = .rename(first) }
        } else {
            Button("Batch Rename…") { model.sheet = .batchRename(urls) }
        }
        Button("Duplicate") { model.duplicate(urls) }
        Button("Make Alias") { model.makeAlias(urls) }
        Button("Make Symbolic Link") { model.makeSymlink(urls) }
        Button(single ? "Compress “\(first.lastPathComponent)”" : "Compress \(urls.count) Items") { model.compress(urls) }
        if urls.contains(where: FileOps.isArchive) {
            Button("Decompress") { model.decompress(urls) }
        }
        if PDFMaker.canCreate(from: urls) {
            Button(single ? "Create PDF from “\(first.lastPathComponent)”" : "Create PDF from \(urls.count) Files") { model.createPDF(urls) }
        }
        Divider()

        Button("Copy") { model.copyToPasteboard(urls) }
        Button("Cut") { model.copyToPasteboard(urls, cut: true) }
        Button("Copy Path") { model.copyPath(urls) }
        if single && !dirExists(first) {
            Button("Copy Contents") { model.copyContents(urls) }
        }
        Divider()

        Button("Copy to Other Pane") { model.copyToOtherPane(urls) }
            .disabled(!model.dualPane)
        Button("Move to Other Pane") { model.moveToOtherPane(urls) }
            .disabled(!model.dualPane)
        Button("Add to Drop Stack") { model.addToDropStack(urls) }
        if folder {
            Button("Add to Sidebar") { model.addToSidebar(urls) }
            Button("Open in Terminal") { model.openInTerminal(first) }
        }
        Button("Add to Bookmarks Bar") { model.addBookmark(urls) }
        TagMenu(model: model, urls: urls)
        Divider()

        Button("Reveal in Finder") { model.revealInFinder(urls) }
        ServicesMenu(model: model, urls: urls)
        Divider()
        Button("Move to Trash") { model.trash(urls) }
    }
}

/// "Open With": the applications that can open every selected item (the default app of the first
/// item first), then "Other…" to pick any application.
struct OpenWithMenu: View {
    let model: WindowModel
    let urls: [URL]

    var body: some View {
        Menu("Open With") {
            let apps = Self.applications(for: urls)
            ForEach(apps, id: \.self) { app in
                Button {
                    model.open(urls, withApplication: app)
                } label: {
                    Label {
                        Text(FileManager.default.displayName(atPath: app.path))
                    } icon: {
                        Image(nsImage: Icons.small(app))
                    }
                }
            }
            if !apps.isEmpty { Divider() }
            Button("Other…") {
                if let app = Panels.chooseApplication() { model.open(urls, withApplication: app) }
            }
        }
    }

    static func applications(for urls: [URL]) -> [URL] {
        guard let first = urls.first else { return [] }
        let others = urls.dropFirst().prefix(50).map { Set(NSWorkspace.shared.urlsForApplications(toOpen: $0).map(\.path)) }
        func opensAll(_ app: URL) -> Bool { others.allSatisfy { $0.contains(app.path) } }
        var seen = Set<String>()
        var out: [URL] = []
        if let preferred = NSWorkspace.shared.urlForApplication(toOpen: first), opensAll(preferred) {
            out.append(preferred)
            seen.insert(preferred.path)
        }
        for app in NSWorkspace.shared.urlsForApplications(toOpen: first) where !seen.contains(app.path) && opensAll(app) {
            seen.insert(app.path)
            out.append(app)
            if out.count >= 24 { break }
        }
        return out
    }
}

struct TagMenu: View {
    let model: WindowModel
    let urls: [URL]

    var body: some View {
        Menu("Tags") {
            let current = urls.map { Set(FileTags.get($0)) }
            ForEach(TagColor.allCases) { tag in
                let allHave = current.allSatisfy { $0.contains(tag.rawValue) }
                Button {
                    model.setTag(tag.rawValue, on: urls, enabled: !allHave)
                } label: {
                    Label {
                        Text(allHave ? "\(tag.rawValue)  ✓" : tag.rawValue)
                    } icon: {
                        Image(nsImage: tag.menuImage)
                    }
                }
            }
            Divider()
            Button("Remove All Tags") { model.clearTags(urls) }
        }
    }
}

/// The macOS Services that accept the clicked items, like Finder's context menu.
struct ServicesMenu: View {
    let model: WindowModel
    let urls: [URL]

    var body: some View {
        let services = SystemServices.services(for: urls)
        let groups = Dictionary(grouping: services.filter { $0.group != nil }, by: { $0.group! })
        Menu("Services") {
            if services.isEmpty {
                Button("No Services Apply") {}.disabled(true)
            }
            ForEach(services.filter { $0.group == nil }) { service in
                Button(service.title) { model.performService(service, on: urls) }
            }
            if !groups.isEmpty {
                Divider()
                ForEach(groups.keys.sorted(), id: \.self) { group in
                    Menu(group) {
                        ForEach(groups[group] ?? []) { service in
                            Button(service.shortTitle) { model.performService(service, on: urls) }
                        }
                    }
                }
            }
            Divider()
            Button("Services Settings…") { SystemServices.openSettings() }
        }
    }
}
