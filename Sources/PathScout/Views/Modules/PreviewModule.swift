import AppKit
import SwiftUI

/// Preview with a Copy / Edit bar. Text files are shown in a read-only, selectable text view
/// (Menlo 11, like Path Finder) so any part can be selected and copied; everything else uses Quick Look.
/// Edit opens text files in the built-in editor and other files in their default app.
struct PreviewModule: View {
    let model: WindowModel
    @State private var kind: FileContent.Kind = .other
    @State private var text: String?
    @State private var selectedText = ""

    var body: some View {
        if let session = model.textEditor {
            TextEditorPane(model: model, session: session)
        } else {
            let url = model.focusURL
            let count = model.activeTab.selection.count
            VStack(spacing: 0) {
                ZStack(alignment: .bottom) {
                    if kind == .text, let text {
                        PlainTextEditor(text: .constant(text), editable: false) { selectedText = $0 }
                    } else {
                        QuickLookView(url: url)
                            .id(model.previewRefresh)
                    }
                    if count > 1 {
                        Text("\(count) items selected — previewing the first")
                            .font(.caption)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.thinMaterial, in: Capsule())
                            .padding(6)
                    }
                }
                if !dirExists(url) {
                    Divider()
                    PreviewActionBar(model: model, url: url, kind: kind, selection: kind == .text ? selectedText : "")
                }
            }
            .task(id: "\(url.path)#\(model.previewRefresh)") { await load(url) }
        }
    }

    private func load(_ url: URL) async {
        selectedText = ""
        let detected = FileContent.kind(of: url)
        guard detected == .text else {
            kind = detected
            text = nil
            return
        }
        let loaded = await Task.detached(priority: .userInitiated) { try? FileContent.loadText(url).text }.value
        guard !Task.isCancelled else { return }
        // Too large or unreadable as text: fall back to Quick Look.
        kind = loaded == nil ? .other : .text
        text = loaded
    }
}

struct PreviewActionBar: View {
    let model: WindowModel
    let url: URL
    let kind: FileContent.Kind
    /// Text selected in the preview; when non-empty, Copy copies just that.
    let selection: String
    @State private var editorName = ""
    @State private var copied = false

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if selection.isEmpty {
                    model.copyContents([url])
                } else {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(selection, forType: .string)
                }
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            } label: {
                Label(copied ? "Copied" : (selection.isEmpty ? FileContent.copyLabel(for: kind) : "Copy Selection"),
                      systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .help(selection.isEmpty
                  ? (kind == .other ? "Copy the file to the clipboard" : "Copy the file's contents to the clipboard")
                  : "Copy the selected text (or press ⌘C)")

            Button { model.edit(url) } label: { Label("Edit", systemImage: "pencil") }
                .help(kind == .text ? "Edit this file here" : "Edit in \(editorName)")

            Spacer(minLength: 4)

            if kind != .text, !editorName.isEmpty {
                Text(editorName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Button { NSWorkspace.shared.open(url) } label: { Image(systemName: "arrow.up.forward.app") }
                .buttonStyle(.borderless)
                .help("Open in \(editorName.isEmpty ? "default app" : editorName)")
        }
        .controlSize(.small)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .task(id: url) {
            copied = false
            editorName = NSWorkspace.shared.urlForApplication(toOpen: url)
                .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? ""
        }
    }
}

struct TextEditorPane: View {
    let model: WindowModel
    @Bindable var session: TextEditSession
    @State private var confirmClose = false
    @State private var selectedText = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(nsImage: Icons.icon(session.url)).resizable().frame(width: 16, height: 16)
                Text(session.url.lastPathComponent)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(session.url.tildePath)
                if session.isDirty {
                    Text("Edited").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Group {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(selectedText.isEmpty ? session.text : selectedText, forType: .string)
                    } label: { Image(systemName: "doc.on.doc") }
                    .help(selectedText.isEmpty ? "Copy all text" : "Copy the selected text")
                    Button { session.revert() } label: { Image(systemName: "arrow.uturn.backward") }
                        .disabled(!session.isDirty)
                        .help("Revert to the saved version")
                    Button { session.save() } label: { Image(systemName: "square.and.arrow.down") }
                        .keyboardShortcut("s")
                        .disabled(!session.isDirty)
                        .help("Save (⌘S)")
                }
                .buttonStyle(.borderless)
                Button("Done") {
                    if session.isDirty { confirmClose = true } else { model.endEditing() }
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            Divider()
            PlainTextEditor(text: $session.text) { selectedText = $0 }
            if let error = session.errorText {
                Divider()
                Text(error).font(.caption).foregroundStyle(.red).padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .confirmationDialog("Save changes to “\(session.url.lastPathComponent)”?", isPresented: $confirmClose) {
            Button("Save") { if session.save() { model.endEditing() } }
            Button("Don't Save", role: .destructive) { model.endEditing() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("“\(session.url.lastPathComponent)” changed on disk", isPresented: $session.externalChange) {
            Button("Overwrite") { session.save(force: true) }
            Button("Reload from Disk") { session.revert() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Another app modified this file after you opened it. Overwrite it with your version, or reload it and lose your changes?")
        }
    }
}

/// Plain-text NSTextView (Menlo 11): selectable, find bar, no smart quotes or autocorrect.
/// Editable with undo for the editor, read-only for the preview. Reports the selected text.
struct PlainTextEditor: NSViewRepresentable {
    @Binding var text: String
    var editable = true
    var onSelectionChange: ((String) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isEditable = editable
        tv.isSelectable = true
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = editable
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        // Path Finder's text preview font.
        tv.font = NSFont(name: "Menlo-Regular", size: 11) ?? .monospacedSystemFont(ofSize: 11, weight: .regular)
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.string = text
        tv.delegate = context.coordinator
        context.coordinator.onSelectionChange = onSelectionChange
        if editable {
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.text = $text
        context.coordinator.onSelectionChange = onSelectionChange
        guard let tv = scroll.documentView as? NSTextView, tv.string != text else { return }
        tv.string = text
        if !editable {
            // A different file: start at the top with nothing selected.
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            tv.scrollRangeToVisible(NSRange(location: 0, length: 0))
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var onSelectionChange: ((String) -> Void)?
        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            text.wrappedValue = tv.string
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView, let report = onSelectionChange else { return }
            let full = tv.string as NSString
            let selected = tv.selectedRanges
                .map(\.rangeValue)
                .filter { $0.length > 0 && NSMaxRange($0) <= full.length }
                .map { full.substring(with: $0) }
                .joined(separator: "\n")
            // Reported asynchronously: this can fire while SwiftUI is updating the view.
            DispatchQueue.main.async { report(selected) }
        }
    }
}
