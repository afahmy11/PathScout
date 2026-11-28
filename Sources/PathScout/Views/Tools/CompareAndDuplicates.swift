import AppKit
import CryptoKit
import SwiftUI

// MARK: - Folder comparison engine

enum CompareStatus: String, CaseIterable, Identifiable {
    case onlyLeft = "Only in Left"
    case onlyRight = "Only in Right"
    case leftNewer = "Left Is Newer"
    case rightNewer = "Right Is Newer"
    case different = "Different"
    case same = "Identical"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .onlyLeft: "arrow.left.circle.fill"
        case .onlyRight: "arrow.right.circle.fill"
        case .leftNewer: "chevron.left.circle"
        case .rightNewer: "chevron.right.circle"
        case .different: "exclamationmark.circle"
        case .same: "equal.circle"
        }
    }

    var color: Color {
        switch self {
        case .onlyLeft, .leftNewer: .blue
        case .onlyRight, .rightNewer: .purple
        case .different: .orange
        case .same: .secondary
        }
    }
}

struct CompareEntry: Identifiable {
    let relPath: String
    let status: CompareStatus
    let isFolder: Bool
    let leftSize: Int64?
    let rightSize: Int64?
    let leftDate: Date?
    let rightDate: Date?
    var id: String { relPath }
}

enum FolderCompare {
    struct Meta {
        let size: Int64
        let date: Date
        let isFolder: Bool
    }

    static func scan(_ requested: URL, recursive: Bool) -> [String: Meta] {
        let root = requested.listingURL
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey, .isPackageKey]
        var out: [String: Meta] = [:]
        let rootPath = root.standardizedFileURL.path
        func meta(_ u: URL) -> Meta {
            let v = try? u.resourceValues(forKeys: Set(keys))
            let folder = (v?.isDirectory ?? false) && !(v?.isPackage ?? false)
            return Meta(size: Int64(v?.fileSize ?? 0), date: v?.contentModificationDate ?? .distantPast, isFolder: folder)
        }
        func rel(_ u: URL) -> String {
            let p = u.standardizedFileURL.path
            return p.hasPrefix(rootPath + "/") ? String(p.dropFirst(rootPath.count + 1)) : u.lastPathComponent
        }
        if recursive {
            guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsPackageDescendants]) else { return out }
            while let u = e.nextObject() as? URL {
                if u.lastPathComponent == ".DS_Store" { continue }
                out[rel(u)] = meta(u)
            }
        } else {
            let urls = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys)) ?? []
            for u in urls where u.lastPathComponent != ".DS_Store" { out[u.lastPathComponent] = meta(u) }
        }
        return out
    }

    static func compare(left: URL, right: URL, recursive: Bool, byContent: Bool) async -> [CompareEntry] {
        let l = scan(left, recursive: recursive)
        let r = scan(right, recursive: recursive)
        var entries: [CompareEntry] = []
        for key in Set(l.keys).union(r.keys) {
            let a = l[key]
            let b = r[key]
            let status: CompareStatus
            if let a, let b {
                if a.isFolder || b.isFolder {
                    if a.isFolder && b.isFolder { continue }
                    status = .different
                } else {
                    let sameDate = abs(a.date.timeIntervalSince(b.date)) < 2
                    var identical = a.size == b.size && (sameDate || byContent)
                    if identical && byContent {
                        identical = FileManager.default.contentsEqual(atPath: left.appendingPathComponent(key).path,
                                                                      andPath: right.appendingPathComponent(key).path)
                    }
                    if identical {
                        status = .same
                    } else if sameDate {
                        status = .different
                    } else {
                        status = a.date > b.date ? .leftNewer : .rightNewer
                    }
                }
            } else {
                status = a != nil ? .onlyLeft : .onlyRight
            }
            entries.append(CompareEntry(relPath: key, status: status, isFolder: (a ?? b)?.isFolder ?? false,
                                        leftSize: a?.size, rightSize: b?.size, leftDate: a?.date, rightDate: b?.date))
        }
        // A folder that exists on one side only stands for everything inside it.
        let soloFolders = entries.filter { ($0.status == .onlyLeft || $0.status == .onlyRight) && $0.isFolder }.map(\.relPath)
        entries.removeAll { e in soloFolders.contains { e.relPath.hasPrefix($0 + "/") } }
        return entries.sorted { $0.relPath.localizedStandardCompare($1.relPath) == .orderedAscending }
    }
}

// MARK: - Compare / sync sheet

struct CompareSheet: View {
    let model: WindowModel
    @State private var left: URL
    @State private var right: URL
    @State private var recursive = true
    @State private var byContent = false
    @State private var showIdentical = false
    @State private var results: [CompareEntry] = []
    @State private var running = false
    @State private var hasRun = false
    @State private var confirmDirection: Bool?
    @Environment(\.dismiss) private var dismiss

    init(model: WindowModel, left: URL, right: URL) {
        self.model = model
        _left = State(initialValue: left)
        _right = State(initialValue: right)
    }

    private var visible: [CompareEntry] { showIdentical ? results : results.filter { $0.status != .same } }

    private func toCopy(leftToRight: Bool) -> [String] {
        let wanted: Set<CompareStatus> = leftToRight ? [.onlyLeft, .leftNewer, .different] : [.onlyRight, .rightNewer, .different]
        return results.filter { wanted.contains($0.status) }.map(\.relPath)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Compare & Synchronize Folders").font(.headline)
            folderRow("Left", $left)
            folderRow("Right", $right)
            HStack(spacing: 16) {
                Toggle("Include sub-folders", isOn: $recursive)
                Toggle("Compare contents byte-by-byte", isOn: $byContent)
                Toggle("Show identical items", isOn: $showIdentical)
                Spacer()
                Button {
                    Task { await runCompare() }
                } label: {
                    if running { ProgressView().controlSize(.small) } else { Text("Compare") }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(running)
            }

            Table(visible) {
                TableColumn("") { e in
                    Image(systemName: e.status.symbol).foregroundStyle(e.status.color).help(e.status.rawValue)
                }
                .width(22)
                TableColumn("Item") { e in
                    Text(e.relPath + (e.isFolder ? "/" : "")).lineLimit(1).truncationMode(.middle)
                }
                .width(min: 200, ideal: 320)
                TableColumn("Status") { e in Text(e.status.rawValue).foregroundStyle(e.status.color) }
                    .width(min: 90, ideal: 110)
                TableColumn("Left") { e in Text(describe(e.leftSize, e.leftDate, folder: e.isFolder)).foregroundStyle(.secondary) }
                    .width(min: 120, ideal: 180)
                TableColumn("Right") { e in Text(describe(e.rightSize, e.rightDate, folder: e.isFolder)).foregroundStyle(.secondary) }
                    .width(min: 120, ideal: 180)
            }
            .overlay {
                if !hasRun {
                    ContentUnavailableView("Choose two folders and click Compare", systemImage: "arrow.left.arrow.right")
                } else if visible.isEmpty && !running {
                    ContentUnavailableView("Folders Are Identical", systemImage: "checkmark.circle")
                }
            }

            HStack {
                summary
                Spacer()
                Button("Copy Left → Right (\(toCopy(leftToRight: true).count))") { confirmDirection = true }
                    .disabled(toCopy(leftToRight: true).isEmpty || running)
                Button("Copy Right → Left (\(toCopy(leftToRight: false).count))") { confirmDirection = false }
                    .disabled(toCopy(leftToRight: false).isEmpty || running)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 960, height: 620)
        .confirmationDialog(
            "Synchronize folders?",
            isPresented: Binding(get: { confirmDirection != nil }, set: { if !$0 { confirmDirection = nil } }),
            presenting: confirmDirection
        ) { leftToRight in
            Button("Copy \(toCopy(leftToRight: leftToRight).count) Items") { sync(leftToRight: leftToRight) }
            Button("Cancel", role: .cancel) {}
        } message: { leftToRight in
            Text("Missing and newer items are copied \(leftToRight ? "from the left folder into the right" : "from the right folder into the left"). Older copies on the other side are replaced.")
        }
    }

    private var summary: some View {
        let counts = Dictionary(grouping: results, by: \.status).mapValues(\.count)
        return HStack(spacing: 10) {
            ForEach(CompareStatus.allCases) { s in
                if let n = counts[s], n > 0 {
                    Label("\(n)", systemImage: s.symbol).foregroundStyle(s.color).help(s.rawValue)
                }
            }
        }
        .font(.caption)
    }

    private func folderRow(_ title: String, _ binding: Binding<URL>) -> some View {
        HStack {
            Text(title).frame(width: 40, alignment: .trailing).foregroundStyle(.secondary)
            Image(nsImage: Icons.icon(binding.wrappedValue)).resizable().frame(width: 16, height: 16)
            Text(binding.wrappedValue.tildePath).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("Choose…") {
                if let u = Panels.chooseFolder(startingAt: binding.wrappedValue) { binding.wrappedValue = u.asDirectory }
            }
        }
    }

    private func describe(_ size: Int64?, _ date: Date?, folder: Bool) -> String {
        guard let size else { return "—" }
        return folder ? "Folder" : "\(Fmt.size(size))  ·  \(Fmt.date(date))"
    }

    private func runCompare() async {
        running = true
        results = await FolderCompare.compare(left: left, right: right, recursive: recursive, byContent: byContent)
        running = false
        hasRun = true
    }

    private func sync(leftToRight: Bool) {
        let paths = toCopy(leftToRight: leftToRight)
        let src = leftToRight ? left : right
        let dst = leftToRight ? right : left
        running = true
        Task {
            let result = await Task.detached { Result { try FileOps.sync(relPaths: paths, from: src, to: dst) } }.value
            if case .failure(let error) = result { model.alertMessage = error.localizedDescription }
            model.refreshAll()
            await runCompare()
        }
    }
}

// MARK: - Duplicate finder

struct DuplicateGroup: Identifiable {
    let id = UUID()
    let size: Int64
    let files: [URL]
    var wasted: Int64 { size * Int64(files.count - 1) }
}

enum DuplicateFinder {
    static func find(in root: URL, includeHidden: Bool, minSize: Int64) async -> (groups: [DuplicateGroup], scanned: Int) {
        var bySize: [Int64: [URL]] = [:]
        var scanned = 0
        var opts: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !includeHidden { opts.insert(.skipsHiddenFiles) }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
        if let e = FileManager.default.enumerator(at: root.listingURL, includingPropertiesForKeys: Array(keys), options: opts) {
            while let u = e.nextObject() as? URL {
                if Task.isCancelled { return ([], scanned) }
                guard let v = try? u.resourceValues(forKeys: keys), v.isRegularFile == true, v.isSymbolicLink != true else { continue }
                let size = Int64(v.fileSize ?? 0)
                scanned += 1
                if size >= max(1, minSize) { bySize[size, default: []].append(u) }
            }
        }
        var groups: [DuplicateGroup] = []
        for (size, urls) in bySize where urls.count > 1 {
            if Task.isCancelled { break }
            // Cheap pass on the first 64 KB, then a full hash for the survivors.
            for partial in Dictionary(grouping: urls, by: { hash($0, limit: 64 * 1024) ?? UUID().uuidString }).values where partial.count > 1 {
                let full = size <= 64 * 1024 ? [partial] : Array(Dictionary(grouping: partial, by: { hash($0, limit: nil) ?? UUID().uuidString }).values)
                for g in full where g.count > 1 {
                    groups.append(DuplicateGroup(size: size, files: g.sorted { $0.path < $1.path }))
                }
            }
        }
        return (groups.sorted { $0.wasted > $1.wasted }, scanned)
    }

    static func hash(_ url: URL, limit: Int?) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        var read = 0
        while true {
            guard let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
            hasher.update(data: chunk)
            read += chunk.count
            if let limit, read >= limit { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

struct DuplicatesSheet: View {
    let model: WindowModel
    @State var root: URL
    @State private var groups: [DuplicateGroup] = []
    @State private var running = false
    @State private var status = "Choose a folder and click Scan."
    @State private var includeHidden = false
    @State private var minKB = 1
    @State private var trashed: Set<URL> = []
    @State private var task: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Find Duplicates").font(.headline)
            HStack {
                Image(nsImage: Icons.icon(root)).resizable().frame(width: 16, height: 16)
                Text(root.tildePath).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Choose…") { if let u = Panels.chooseFolder(startingAt: root) { root = u } }
            }
            HStack(spacing: 16) {
                Toggle("Include hidden files", isOn: $includeHidden)
                Stepper("Ignore files under \(minKB) KB", value: $minKB, in: 0...102_400)
                Spacer()
                if running {
                    Button("Stop") { task?.cancel() }
                } else {
                    Button("Scan", action: scan).keyboardShortcut(.defaultAction)
                }
            }
            List {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.files, id: \.self) { file in
                            HStack(spacing: 6) {
                                Image(nsImage: Icons.icon(file)).resizable().frame(width: 16, height: 16)
                                Text(file.tildePath)
                                    .lineLimit(1).truncationMode(.middle)
                                    .strikethrough(trashed.contains(file))
                                    .foregroundStyle(trashed.contains(file) ? .secondary : .primary)
                                Spacer()
                                Button("Reveal") { model.revealInFinder([file]) }
                                Button("Trash") {
                                    model.trash([file])
                                    trashed.insert(file)
                                }
                                .disabled(trashed.contains(file))
                            }
                            .controlSize(.small)
                        }
                    } header: {
                        Text("\(group.files.count) files · \(Fmt.size(group.size)) each · \(Fmt.size(group.wasted)) wasted")
                    }
                }
            }
            .overlay {
                if running { ProgressView("Scanning…") }
            }
            HStack {
                Text(status).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 820, height: 600)
    }

    private func scan() {
        running = true
        groups = []
        trashed = []
        status = "Scanning…"
        let r = root
        let hidden = includeHidden
        let min = Int64(minKB) * 1024
        task = Task {
            let result = await DuplicateFinder.find(in: r, includeHidden: hidden, minSize: min)
            groups = result.groups
            running = false
            let wasted = result.groups.reduce(Int64(0)) { $0 + $1.wasted }
            status = Task.isCancelled
                ? "Stopped."
                : (result.groups.isEmpty
                    ? "No duplicates among \(result.scanned) files."
                    : "\(result.groups.count) duplicate groups in \(result.scanned) files — \(Fmt.size(wasted)) could be freed.")
        }
    }
}
