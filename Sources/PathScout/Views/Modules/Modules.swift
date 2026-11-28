import AppKit
import ImageIO
import Quartz
import SwiftUI

// MARK: - Preview

struct QuickLookView: NSViewRepresentable {
    let url: URL?

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.autostarts = true
        view.shouldCloseWithWindow = false
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL)?.path != url?.path {
            view.previewItem = url.map { $0 as NSURL }
        }
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) {
        view.close()
    }
}

// MARK: - Info

struct FileInfo {
    var url: URL
    var kind = ""
    var uti = ""
    var size: Int64 = 0
    var isDirectory = false
    var created: Date?
    var modified: Date?
    var accessed: Date?
    var owner = ""
    var group = ""
    var permissions = 0
    var inode: UInt64 = 0
    var hardLinks = 0
    var locked = false
    var hidden = false
    var linkTarget: String?
    var dimensions: String?
    var tags: [String] = []
    var xattrs: [String] = []

    static func load(_ url: URL) -> FileInfo {
        var info = FileInfo(url: url)
        let keys: Set<URLResourceKey> = [.localizedTypeDescriptionKey, .contentTypeKey, .fileSizeKey, .isDirectoryKey,
                                         .creationDateKey, .contentModificationDateKey, .contentAccessDateKey,
                                         .isHiddenKey, .tagNamesKey, .isPackageKey]
        if let v = try? url.resourceValues(forKeys: keys) {
            info.kind = v.localizedTypeDescription ?? ""
            info.uti = v.contentType?.identifier ?? ""
            info.size = Int64(v.fileSize ?? 0)
            info.isDirectory = v.isDirectory ?? false
            info.created = v.creationDate
            info.modified = v.contentModificationDate
            info.accessed = v.contentAccessDate
            info.hidden = v.isHidden ?? false
            info.tags = v.tagNames ?? []
        }
        if let a = try? FileManager.default.attributesOfItem(atPath: url.path) {
            info.owner = a[.ownerAccountName] as? String ?? ""
            info.group = a[.groupOwnerAccountName] as? String ?? ""
            info.permissions = (a[.posixPermissions] as? NSNumber)?.intValue ?? 0
            info.inode = (a[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            info.hardLinks = (a[.referenceCount] as? NSNumber)?.intValue ?? 0
            info.locked = (a[.immutable] as? NSNumber)?.boolValue ?? false
            if (a[.type] as? FileAttributeType) == .typeSymbolicLink {
                info.linkTarget = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)
            }
        }
        if info.linkTarget == nil, let r = try? URL(resolvingAliasFileAt: url), r.path != url.path {
            info.linkTarget = r.path
        }
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
            info.dimensions = "\(w) × \(h) pixels"
        }
        info.xattrs = listXattrs(url)
        return info
    }

    static func listXattrs(_ url: URL) -> [String] {
        let length = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
        guard length > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: length)
        guard listxattr(url.path, &buffer, length, XATTR_NOFOLLOW) > 0 else { return [] }
        return buffer.split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
    }
}

func symbolicPermissions(_ mode: Int, directory: Bool) -> String {
    let chars: [(Int, Character)] = [(0o400, "r"), (0o200, "w"), (0o100, "x"), (0o040, "r"), (0o020, "w"),
                                     (0o010, "x"), (0o004, "r"), (0o002, "w"), (0o001, "x")]
    return (directory ? "d" : "-") + String(chars.map { mode & $0.0 != 0 ? $0.1 : "-" })
}

struct InfoModule: View {
    let model: WindowModel
    @State private var info: FileInfo?
    @State private var totalSize: Int64?

    var body: some View {
        let urls = model.selectedURLs
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if urls.count > 1 {
                    multiple(urls)
                } else if let info {
                    single(info)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: urls.count > 1 ? urls.map(\.path).joined(separator: "|") : model.focusURL.path) {
            totalSize = nil
            if urls.count > 1 {
                var total: Int64 = 0
                for u in urls { total += await FileSizer.size(of: u) }
                if !Task.isCancelled { totalSize = total }
            } else {
                let u = model.focusURL
                let loaded = FileInfo.load(u)
                info = loaded
                if loaded.isDirectory {
                    let s = await FileSizer.size(of: u)
                    if !Task.isCancelled { totalSize = s }
                }
            }
        }
    }

    @ViewBuilder private func multiple(_ urls: [URL]) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.on.doc").font(.system(size: 34)).foregroundStyle(.secondary)
            VStack(alignment: .leading) {
                Text("\(urls.count) items").font(.headline)
                Text(totalSize.map(Fmt.size) ?? "Calculating size…").foregroundStyle(.secondary)
            }
        }
        Divider()
        ForEach(urls.prefix(60), id: \.self) { u in
            HStack(spacing: 6) {
                Image(nsImage: Icons.icon(u)).resizable().frame(width: 16, height: 16)
                Text(u.lastPathComponent).lineLimit(1).truncationMode(.middle)
            }
            .font(.system(size: 11))
        }
    }

    @ViewBuilder private func single(_ info: FileInfo) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(nsImage: Icons.icon(info.url)).resizable().frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(info.url.displayName).font(.headline).lineLimit(3).textSelection(.enabled)
                Text(info.kind).foregroundStyle(.secondary)
                TagDots(tags: info.tags)
            }
        }

        section("General") {
            row("Size", info.isDirectory ? (totalSize.map(Fmt.size) ?? "Calculating…") : "\(Fmt.size(info.size)) (\(info.size.formatted()) bytes)")
            row("Where", info.url.deletingLastPathComponent().tildePath)
            if let d = info.dimensions { row("Dimensions", d) }
            if let t = info.linkTarget { row("Original", t) }
            if !info.uti.isEmpty { row("Type", info.uti) }
        }
        section("Dates") {
            row("Created", Fmt.date(info.created))
            row("Modified", Fmt.date(info.modified))
            row("Opened", Fmt.date(info.accessed))
        }
        section("Ownership") {
            row("Owner", info.owner)
            row("Group", info.group)
            row("Permissions", "\(symbolicPermissions(info.permissions, directory: info.isDirectory))  (\(String(format: "%o", info.permissions & 0o7777)))")
        }
        section("Attributes") {
            row("Locked", info.locked ? "Yes" : "No")
            row("Hidden", info.hidden ? "Yes" : "No")
            row("Inode", "\(info.inode)")
            row("Hard links", "\(info.hardLinks)")
        }
        if !info.xattrs.isEmpty {
            section("Extended Attributes") {
                ForEach(info.xattrs, id: \.self) { name in
                    GridRow {
                        Text("").gridColumnAlignment(.trailing)
                        Text(name).font(.custom("Menlo", size: 10)).textSelection(.enabled)
                    }
                }
            }
        }
        HStack {
            Button("Copy Path") { model.copyPath([info.url]) }
            Button("Reveal in Finder") { model.revealInFinder([info.url]) }
        }
        .controlSize(.small)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 3) {
                content()
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).textSelection(.enabled).lineLimit(4)
        }
        .font(.system(size: 11))
    }
}

// MARK: - Permissions

struct PermissionsModule: View {
    let model: WindowModel
    @State private var mode = 0
    @State private var original = 0
    @State private var locked = false
    @State private var originalLocked = false
    @State private var owner = ""
    @State private var group = ""
    @State private var isDirectory = false

    private var targets: [URL] {
        let s = model.selectedURLs
        return s.isEmpty ? [model.activeTab.url] : s
    }

    var body: some View {
        let url = targets[0]
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(nsImage: Icons.icon(url)).resizable().frame(width: 32, height: 32)
                    VStack(alignment: .leading) {
                        Text(targets.count > 1 ? "\(targets.count) items" : url.displayName).font(.headline).lineLimit(2)
                        Text("Owner: \(owner)   Group: \(group)").font(.caption).foregroundStyle(.secondary)
                    }
                }

                Grid(alignment: .center, horizontalSpacing: 18, verticalSpacing: 8) {
                    GridRow {
                        Text("")
                        Text("Read").font(.caption).foregroundStyle(.secondary)
                        Text("Write").font(.caption).foregroundStyle(.secondary)
                        Text(isDirectory ? "Search" : "Execute").font(.caption).foregroundStyle(.secondary)
                    }
                    permissionRow("Owner", shift: 6)
                    permissionRow("Group", shift: 3)
                    permissionRow("Everyone", shift: 0)
                }

                HStack(spacing: 10) {
                    Text(String(format: "%03o", mode & 0o777)).font(.system(.body, design: .monospaced))
                    Text(symbolicPermissions(mode, directory: isDirectory)).font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Toggle("Locked (immutable)", isOn: $locked)

                HStack {
                    Button("Revert") {
                        mode = original
                        locked = originalLocked
                    }
                    .disabled(mode == original && locked == originalLocked)
                    Button("Apply") {
                        model.setPermissions(targets, mode: mode, locked: locked)
                        original = mode
                        originalLocked = locked
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(mode == original && locked == originalLocked)
                }
                .controlSize(.small)

                if targets.count > 1 {
                    Text("Apply sets these permissions on all \(targets.count) selected items.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 11))
        .controlSize(.small)
        .task(id: targets.map(\.path).joined(separator: "|")) { load(url) }
    }

    private func permissionRow(_ title: String, shift: Int) -> some View {
        GridRow {
            Text(title).frame(maxWidth: .infinity, alignment: .trailing)
            ForEach([2, 1, 0], id: \.self) { bit in
                Toggle("", isOn: Binding(
                    get: { mode & (1 << (bit + shift)) != 0 },
                    set: { on in mode = on ? mode | (1 << (bit + shift)) : mode & ~(1 << (bit + shift)) }))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
            }
        }
    }

    private func load(_ url: URL) {
        let a = try? FileManager.default.attributesOfItem(atPath: url.path)
        original = (a?[.posixPermissions] as? NSNumber)?.intValue ?? 0
        mode = original
        originalLocked = (a?[.immutable] as? NSNumber)?.boolValue ?? false
        locked = originalLocked
        owner = a?[.ownerAccountName] as? String ?? "?"
        group = a?[.groupOwnerAccountName] as? String ?? "?"
        isDirectory = (a?[.type] as? FileAttributeType) == .typeDirectory
    }
}

// MARK: - Hex viewer

enum HexDump {
    static let limit = 64 * 1024

    static func load(_ url: URL) async -> (lines: [String], note: String) {
        if dirExists(url) { return ([], "Select a file to see its bytes.") }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return ([], "Can't read this file.") }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: limit)) ?? Data()
        let total = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? data.count
        let bytes = [UInt8](data)
        var lines: [String] = []
        lines.reserveCapacity(bytes.count / 16 + 1)
        let hexDigits = Array("0123456789abcdef")
        var offset = 0
        while offset < bytes.count {
            let chunk = bytes[offset..<min(offset + 16, bytes.count)]
            var hex = ""
            var ascii = ""
            for (i, b) in chunk.enumerated() {
                hex.append(hexDigits[Int(b >> 4)])
                hex.append(hexDigits[Int(b & 0x0F)])
                hex.append(i == 7 ? "  " : " ")
                ascii.append(b >= 0x20 && b < 0x7F ? Character(UnicodeScalar(b)) : ".")
            }
            let pad = String(repeating: " ", count: max(0, 49 - hex.count))
            lines.append(String(format: "%08x  ", offset) + hex + pad + " |" + ascii + "|")
            offset += 16
        }
        let note = total > limit ? "Showing the first 64 KB of \(Fmt.size(Int64(total)))" : "\(Fmt.size(Int64(total)))"
        return (lines, data.isEmpty ? "Empty file" : note)
    }
}

struct HexModule: View {
    let model: WindowModel
    @State private var lines: [String] = []
    @State private var note = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines.indices, id: \.self) { i in
                        Text(lines[i])
                    }
                }
                .font(.custom("Menlo", size: 11))
                .textSelection(.enabled)
                .padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor))
            Divider()
            Text(note).font(.caption).foregroundStyle(.secondary).padding(4)
        }
        .task(id: model.focusURL) {
            let result = await HexDump.load(model.focusURL)
            lines = result.lines
            note = result.note
        }
    }
}

// MARK: - Terminal

struct ShellModule: View {
    let model: WindowModel
    @State private var input = ""
    @State private var historyIndex: Int?
    @FocusState private var inputFocused: Bool

    private var shell: ShellSession { model.shell }
    private let mono = Font.custom("Menlo", size: 11)

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(shell.output.isEmpty
                         ? "Runs commands in the current folder (zsh). `cd` moves the browser too.\nTry: ls -la, git status, du -sh *"
                         : shell.output)
                        .font(mono)
                        .foregroundStyle(shell.output.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    Color.clear.frame(height: 1).id("bottom")
                }
                .background(Color(nsColor: .textBackgroundColor))
                .onChange(of: shell.output) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            }
            Divider()
            HStack(spacing: 6) {
                Text("\(shell.cwd.lastPathComponent.isEmpty ? "/" : shell.cwd.lastPathComponent) %")
                    .font(mono)
                    .foregroundStyle(.secondary)
                TextField("command", text: $input)
                    .textFieldStyle(.plain)
                    .font(mono)
                    .focused($inputFocused)
                    .onSubmit(submit)
                    .onKeyPress(.upArrow) { recall(-1); return .handled }
                    .onKeyPress(.downArrow) { recall(1); return .handled }
                if shell.isRunning {
                    ProgressView().controlSize(.small)
                    Button { shell.stop() } label: { Image(systemName: "stop.fill") }
                        .buttonStyle(.borderless).help("Stop")
                }
                Button { shell.clear() } label: { Image(systemName: "eraser") }
                    .buttonStyle(.borderless).help("Clear")
                Button { model.openInTerminal(shell.cwd) } label: { Image(systemName: "apple.terminal") }
                    .buttonStyle(.borderless).help("Open in Terminal.app")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        }
        .onAppear { if !shell.isRunning { shell.cwd = model.activeTab.url } }
        .onChange(of: model.activeTab.url) { _, url in if !shell.isRunning { shell.cwd = url } }
    }

    private func submit() {
        let cmd = input
        input = ""
        historyIndex = nil
        shell.cwd = model.activeTab.url
        shell.run(cmd) { url in model.activeTab.navigate(to: url) }
        inputFocused = true
    }

    private func recall(_ delta: Int) {
        let history = shell.history
        guard !history.isEmpty else { return }
        let next = (historyIndex ?? history.count) + delta
        if next >= history.count {
            historyIndex = nil
            input = ""
        } else {
            historyIndex = max(0, next)
            input = history[historyIndex!]
        }
    }
}

// MARK: - Size browser

struct SizeEntry: Identifiable {
    let url: URL
    var size: Int64
    let isFolder: Bool
    var done: Bool
    var id: URL { url }
}

struct SizeBrowserModule: View {
    let model: WindowModel
    @State private var entries: [SizeEntry] = []
    @State private var scanning = false

    private var total: Int64 { entries.reduce(0) { $0 + $1.size } }

    var body: some View {
        let dir = model.activeTab.url
        VStack(spacing: 0) {
            HStack {
                Image(nsImage: Icons.icon(dir)).resizable().frame(width: 16, height: 16)
                Text(dir.displayName).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer()
                if scanning { ProgressView().controlSize(.small) }
                Text(Fmt.size(total)).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .padding(8)
            Divider()
            List(entries) { entry in
                SizeRow(entry: entry, total: total)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        if entry.isFolder { model.activeTab.navigate(to: entry.url) } else { NSWorkspace.shared.open(entry.url) }
                    }
                    .contextMenu {
                        Button("Open") { model.open([entry.url]) }
                        Button("Reveal in Finder") { model.revealInFinder([entry.url]) }
                        Divider()
                        Button("Move to Trash") { model.trash([entry.url]) }
                    }
            }
            .listStyle(.plain)
        }
        .task(id: "\(dir.path)#\(model.activeTab.showHidden)") { await scan(dir, showHidden: model.activeTab.showHidden) }
    }

    private func scan(_ dir: URL, showHidden: Bool) async {
        scanning = true
        defer { scanning = false }
        let opts: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
        let children = (try? FileManager.default.contentsOfDirectory(at: dir.listingURL, includingPropertiesForKeys: [.isDirectoryKey], options: opts)) ?? []
        var result = children.map { SizeEntry(url: $0, size: 0, isFolder: dirExists($0) && !isPackage($0), done: false) }
        entries = result
        for i in result.indices {
            if Task.isCancelled { return }
            result[i].size = await FileSizer.size(of: result[i].url)
            result[i].done = true
            if i % 3 == 0 || i == result.count - 1 {
                entries = result.sorted { $0.size > $1.size }
            }
        }
        entries = result.sorted { $0.size > $1.size }
    }
}

struct SizeRow: View {
    let entry: SizeEntry
    let total: Int64

    /// Path Finder's Size Browser: 32 pt icon, bold 13 pt name, 13 pt size, 10 pt grey details.
    var body: some View {
        let fraction = total > 0 ? Double(entry.size) / Double(total) : 0
        HStack(spacing: 8) {
            Image(nsImage: Icons.icon(entry.url)).resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(entry.url.lastPathComponent)
                        .font(.system(size: 13, weight: .bold))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(entry.done ? Fmt.size(entry.size) : "…")
                        .font(.system(size: 13))
                        .monospacedDigit()
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.07))
                        Capsule().fill(entry.isFolder ? Color.accentColor : Color.orange)
                            .frame(width: max(2, geo.size.width * fraction))
                    }
                }
                .frame(height: 4)
                Text(String(format: "%.1f%% of folder", fraction * 100) + (entry.isFolder ? " · Folder" : ""))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Drop stack

struct DropStackModule: View {
    @Bindable var model: WindowModel

    var body: some View {
        VStack(spacing: 0) {
            if model.dropStack.isEmpty {
                ContentUnavailableView {
                    Label("Drop Stack Is Empty", systemImage: "tray")
                } description: {
                    Text("Drag files here to collect them from different folders, then copy or move them all at once.")
                }
            } else {
                List {
                    ForEach(model.dropStack, id: \.self) { url in
                        HStack(spacing: 6) {
                            Image(nsImage: Icons.icon(url)).resizable().frame(width: 20, height: 20)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(url.lastPathComponent).lineLimit(1)
                                Text(url.deletingLastPathComponent().tildePath).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                        .contextMenu {
                            Button("Reveal in Finder") { model.revealInFinder([url]) }
                            Button("Remove from Stack") { model.dropStack.removeAll { $0 == url } }
                        }
                    }
                    .onDelete { model.dropStack.remove(atOffsets: $0) }
                }
                .listStyle(.plain)
            }
            Divider()
            HStack {
                Button("Copy to Current Folder") { model.transferDropStack(move: false) }
                Button("Move to Current Folder") { model.transferDropStack(move: true) }
                Spacer()
                Button("Clear") { model.dropStack.removeAll() }
            }
            .controlSize(.small)
            .disabled(model.dropStack.isEmpty)
            .padding(6)
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.addToDropStack(urls)
            return !urls.isEmpty
        }
    }
}
