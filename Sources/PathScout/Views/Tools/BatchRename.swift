import SwiftUI

struct BatchRenameSheet: View {
    enum CaseStyle: String, CaseIterable, Identifiable {
        case lower = "lowercase", upper = "UPPERCASE", title = "Title Case"
        var id: String { rawValue }
    }

    enum SequencePosition: String, CaseIterable, Identifiable {
        case replace = "Replace name", prefix = "Before name", suffix = "After name"
        var id: String { rawValue }
    }

    struct Preview: Identifiable {
        let url: URL
        let newName: String
        let conflict: Bool
        var id: URL { url }
        var changed: Bool { newName != url.lastPathComponent }
    }

    let model: WindowModel
    let urls: [URL]
    @Environment(\.dismiss) private var dismiss

    @State private var useReplace = true
    @State private var find = ""
    @State private var replaceWith = ""
    @State private var useRegex = false
    @State private var ignoreCase = true

    @State private var useAffix = false
    @State private var prefix = ""
    @State private var suffix = ""

    @State private var useCase = false
    @State private var caseStyle: CaseStyle = .lower

    @State private var useSequence = false
    @State private var baseName = "File"
    @State private var start = 1
    @State private var digits = 3
    @State private var position: SequencePosition = .replace

    @State private var renameExtension = false

    var body: some View {
        let previews = makePreviews()
        let changes = previews.filter(\.changed).count
        let conflicts = previews.contains(where: \.conflict)

        VStack(alignment: .leading, spacing: 12) {
            Text("Batch Rename \(urls.count) Items").font(.headline)
            HStack(alignment: .top, spacing: 16) {
                Form {
                    Section {
                        Toggle("Replace text", isOn: $useReplace)
                        if useReplace {
                            TextField("Find", text: $find, prompt: Text("text to find"))
                            TextField("Replace with", text: $replaceWith, prompt: Text("replacement"))
                            Toggle("Regular expression", isOn: $useRegex)
                            Toggle("Ignore case", isOn: $ignoreCase)
                        }
                    }
                    Section {
                        Toggle("Add text", isOn: $useAffix)
                        if useAffix {
                            TextField("Prefix", text: $prefix, prompt: Text("before name"))
                            TextField("Suffix", text: $suffix, prompt: Text("after name"))
                        }
                    }
                    Section {
                        Toggle("Change case", isOn: $useCase)
                        if useCase {
                            Picker("Case", selection: $caseStyle) {
                                ForEach(CaseStyle.allCases) { Text($0.rawValue).tag($0) }
                            }
                        }
                    }
                    Section {
                        Toggle("Number sequentially", isOn: $useSequence)
                        if useSequence {
                            Picker("Position", selection: $position) {
                                ForEach(SequencePosition.allCases) { Text($0.rawValue).tag($0) }
                            }
                            if position == .replace { TextField("Base name", text: $baseName) }
                            Stepper("Start at \(start)", value: $start, in: 0...100_000)
                            Stepper("Digits: \(digits)", value: $digits, in: 1...8)
                        }
                    }
                    Section {
                        Toggle("Include file extension", isOn: $renameExtension)
                    }
                }
                .formStyle(.grouped)
                .frame(width: 320)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Preview").font(.subheadline).foregroundStyle(.secondary)
                    List(previews) { p in
                        HStack(spacing: 6) {
                            Text(p.url.lastPathComponent)
                                .foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
                            Text(p.newName)
                                .foregroundStyle(p.conflict ? Color.red : (p.changed ? Color.primary : Color.secondary))
                                .fontWeight(p.changed ? .medium : .regular)
                                .lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.system(size: 12))
                    }
                    .listStyle(.bordered(alternatesRowBackgrounds: true))
                    Text(conflicts ? "Some new names clash with each other or with existing files." : "\(changes) of \(urls.count) names will change.")
                        .font(.caption)
                        .foregroundStyle(conflicts ? .red : .secondary)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename") {
                    model.batchRename(previews.filter(\.changed).map { ($0.url, $0.newName) })
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(changes == 0 || conflicts)
            }
        }
        .padding(20)
        .frame(width: 900, height: 600)
    }

    private func makePreviews() -> [Preview] {
        let names = urls.enumerated().map { transform($1, index: $0) }
        var counts: [String: Int] = [:]
        for (u, n) in zip(urls, names) {
            counts[u.deletingLastPathComponent().path + "/" + n.lowercased(), default: 0] += 1
        }
        let sources = Set(urls.map { $0.standardizedFileURL.path.lowercased() })
        return zip(urls, names).map { u, n in
            let key = u.deletingLastPathComponent().path + "/" + n.lowercased()
            let dest = u.deletingLastPathComponent().appendingPathComponent(n)
            let clashesWithOther = itemExists(dest) && !sources.contains(dest.standardizedFileURL.path.lowercased())
            let invalid = n.isEmpty || n.contains("/") || n.contains(":")
            return Preview(url: u, newName: n, conflict: (counts[key] ?? 0) > 1 || clashesWithOther || invalid)
        }
    }

    private func transform(_ url: URL, index: Int) -> String {
        let full = url.lastPathComponent
        let ext = (renameExtension || isBrowsableFolder(url)) ? "" : url.pathExtension
        var name = ext.isEmpty ? full : String(full.dropLast(ext.count + 1))

        if useReplace, !find.isEmpty {
            if useRegex {
                if let re = try? NSRegularExpression(pattern: find, options: ignoreCase ? [.caseInsensitive] : []) {
                    name = re.stringByReplacingMatches(in: name, range: NSRange(name.startIndex..., in: name), withTemplate: replaceWith)
                }
            } else {
                name = name.replacingOccurrences(of: find, with: replaceWith, options: ignoreCase ? [.caseInsensitive] : [])
            }
        }
        if useCase {
            switch caseStyle {
            case .lower: name = name.lowercased()
            case .upper: name = name.uppercased()
            case .title: name = name.capitalized
            }
        }
        if useSequence {
            let number = String(format: "%0\(digits)d", start + index)
            switch position {
            case .replace: name = baseName + number
            case .prefix: name = number + " " + name
            case .suffix: name = name + " " + number
            }
        }
        if useAffix { name = prefix + name + suffix }
        return ext.isEmpty ? name : name + "." + ext
    }
}
