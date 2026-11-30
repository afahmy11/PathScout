import AppKit
import SwiftUI

struct ToolSheetView: View {
    let model: WindowModel
    let sheet: ToolSheet

    var body: some View {
        switch sheet {
        case .newFolder(let dir):
            NameSheet(title: "New Folder", message: "in “\(dir.displayName)”", initial: "untitled folder", actionTitle: "Create") {
                model.createFolder(named: $0, in: dir)
            }
        case .newFile(let dir):
            NameSheet(title: "New File", message: "in “\(dir.displayName)”", initial: "untitled.txt", actionTitle: "Create") {
                model.createFile(named: $0, in: dir)
            }
        case .rename(let url):
            NameSheet(title: "Rename", message: url.deletingLastPathComponent().tildePath, initial: url.lastPathComponent, actionTitle: "Rename",
                      selection: renameSelection(for: url.lastPathComponent, isFolder: isBrowsableFolder(url))) {
                model.rename(url, to: $0)
            }
        case .batchRename(let urls):
            BatchRenameSheet(model: model, urls: urls)
        case .compare(let left, let right):
            CompareSheet(model: model, left: left, right: right)
        case .duplicates(let root):
            DuplicatesSheet(model: model, root: root)
        case .goToFolder:
            GoToFolderSheet(model: model)
        case .selectPattern:
            SelectPatternSheet(model: model)
        case .directoryListing(let url):
            DirectoryListingSheet(url: url)
        }
    }
}

// MARK: - Name prompt

struct NameSheet: View {
    let title: String
    var message: String = ""
    let initial: String
    let actionTitle: String
    /// Initially selected part of the name (default: all of it).
    var selection: NSRange? = nil
    let onCommit: (String) -> Void
    @State private var text = ""
    @State private var ready = false
    @Environment(\.dismiss) private var dismiss

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
            if ready {
                NameTextField(text: $text,
                              selection: selection ?? NSRange(location: 0, length: (text as NSString).length),
                              onSubmit: commit, onCancel: { dismiss() })
                    .frame(width: 360, height: 22)
            } else {
                Color.clear.frame(width: 360, height: 22)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(actionTitle, action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty)
            }
        }
        .padding(20)
        .onAppear {
            text = initial
            ready = true
        }
    }

    private func commit() {
        guard !trimmed.isEmpty else { return }
        onCommit(trimmed)
        dismiss()
    }
}

// MARK: - Go to folder

struct GoToFolderSheet: View {
    let model: WindowModel
    @State private var path = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Go to Folder").font(.headline)
            TextField("~/Documents or /usr/local", text: $path)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .frame(width: 440)
                .onSubmit(go)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            if !PlacesStore.shared.recents.isEmpty {
                Text("Recent").font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(PlacesStore.shared.recents.prefix(10), id: \.self) { u in
                            Button { path = u.tildePath } label: {
                                HStack {
                                    Image(nsImage: Icons.icon(u)).resizable().frame(width: 14, height: 14)
                                    Text(u.tildePath).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(BookmarkButtonStyle())
                        }
                    }
                }
                .frame(maxHeight: 160)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Go", action: go).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }

    private func go() {
        let target = expandPath(path, relativeTo: model.activeTab.url)
        if dirExists(target) {
            model.activeTab.navigate(to: target)
            dismiss()
        } else if itemExists(target) {
            model.activeTab.navigate(to: target.deletingLastPathComponent(), select: target)
            dismiss()
        } else {
            error = "The folder can't be found."
        }
    }
}

// MARK: - Select by pattern

struct SelectPatternSheet: View {
    enum Mode: String, CaseIterable, Identifiable {
        case wildcard = "Wildcard", contains = "Contains", regex = "Regular Expression"
        var id: String { rawValue }
    }

    let model: WindowModel
    @State private var pattern = "*.txt"
    @State private var mode: Mode = .wildcard
    @State private var extend = false
    @Environment(\.dismiss) private var dismiss

    private var matches: [URL] {
        let names = model.activeTab.displayed
        switch mode {
        case .wildcard:
            return names.filter { fnmatch(pattern, $0.name, FNM_CASEFOLD) == 0 }.map(\.url)
        case .contains:
            return names.filter { $0.name.localizedCaseInsensitiveContains(pattern) }.map(\.url)
        case .regex:
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
            return names.filter { re.firstMatch(in: $0.name, range: NSRange($0.name.startIndex..., in: $0.name)) != nil }.map(\.url)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Select Items Matching").font(.headline)
            Picker("Match", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            TextField("Pattern", text: $pattern)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .frame(width: 380)
                .onSubmit(select)
            Toggle("Add to the current selection", isOn: $extend)
            Text("\(matches.count) matching items").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Select", action: select).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }

    private func select() {
        let found = Set(matches)
        model.activeTab.selection = extend ? model.activeTab.selection.union(found) : found
        dismiss()
    }
}

// MARK: - Directory listing

struct DirectoryListingSheet: View {
    let url: URL
    @State private var recursive = false
    @State private var includeHidden = false
    @State private var includeDetails = true
    @State private var text = "Building listing…"
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Directory Listing — \(url.displayName)").font(.headline)
            HStack(spacing: 16) {
                Toggle("Include sub-folders", isOn: $recursive)
                Toggle("Include hidden files", isOn: $includeHidden)
                Toggle("Sizes and dates", isOn: $includeDetails)
            }
            ScrollView([.vertical, .horizontal]) {
                Text(text)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.12)))
            HStack {
                Button("Copy to Clipboard") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                Button("Save…", action: save)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 720, height: 520)
        .task(id: "\(recursive)\(includeHidden)\(includeDetails)") {
            text = await Self.build(url, recursive: recursive, hidden: includeHidden, details: includeDetails)
        }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(url.lastPathComponent) listing.txt"
        if panel.runModal() == .OK, let dest = panel.url {
            try? text.write(to: dest, atomically: true, encoding: .utf8)
        }
    }

    nonisolated static func build(_ root: URL, recursive: Bool, hidden: Bool, details: Bool) async -> String {
        var lines = ["Directory listing for: \(root.path)", "Generated: \(Fmt.date(Date()))", ""]
        var count = 0
        func walk(_ dir: URL, depth: Int) {
            guard count < 20_000 else { return }
            var items = (try? DirectoryLoader.load(dir)) ?? []
            if !hidden { items = items.filter { !$0.isHidden } }
            items.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            for item in items {
                count += 1
                let indent = String(repeating: "    ", count: depth)
                let name = item.isBrowsable ? item.name + "/" : item.name
                if details {
                    let size = item.isBrowsable ? "" : Fmt.size(item.size)
                    let padded = (indent + name).padding(toLength: max(48, indent.count + name.count + 2), withPad: " ", startingAt: 0)
                    lines.append(padded + size.padding(toLength: 12, withPad: " ", startingAt: 0) + Fmt.date(item.modified))
                } else {
                    lines.append(indent + name)
                }
                if recursive, item.isBrowsable, !Task.isCancelled { walk(item.url, depth: depth + 1) }
            }
        }
        walk(root, depth: 0)
        lines.append("")
        lines.append("\(count) items")
        return lines.joined(separator: "\n")
    }
}
