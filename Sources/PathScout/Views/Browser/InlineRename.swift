import AppKit
import SwiftUI

/// The part of a file name that rename selects first: the name without its extension, like Finder
/// ("Report.final.pdf" → "Report.final"). Folders, and names without an extension, select everything.
func renameSelection(for name: String, isFolder: Bool) -> NSRange {
    let full = NSRange(location: 0, length: (name as NSString).length)
    guard !isFolder else { return full }
    let ext = (name as NSString).pathExtension
    guard !ext.isEmpty else { return full }
    let base = (name as NSString).length - (ext as NSString).length - 1
    return base > 0 ? NSRange(location: 0, length: base) : full
}

/// A text field for typing a name. It focuses itself and selects `selection` when it appears.
/// Return submits, Escape cancels; with `commitOnBlur` clicking elsewhere also submits (inline rename).
struct NameTextField: NSViewRepresentable {
    enum Style { case inline, sheet }

    @Binding var text: String
    var selection: NSRange?
    var style: Style = .sheet
    var font: NSFont = .systemFont(ofSize: NSFont.systemFontSize)
    var commitOnBlur = false
    var onSubmit: () -> Void
    var onCancel: () -> Void = {}

    final class Field: NSTextField {
        var initialSelection: NSRange?
        private var focused = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, !focused else { return }
            focused = true
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                window.makeFirstResponder(self)
                if let sel = self.initialSelection, let editor = self.currentEditor() {
                    let length = (editor.string as NSString).length
                    editor.selectedRange = NSRange(location: min(sel.location, length), length: min(sel.length, length - min(sel.location, length)))
                }
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NameTextField
        var finished = false
        init(_ parent: NameTextField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                finish(control, submit: true)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                finish(control, submit: false)
                return true
            default:
                return false
            }
        }

        func controlTextDidEndEditing(_ note: Notification) {
            guard parent.commitOnBlur, !finished, let field = note.object as? NSTextField else { return }
            parent.text = field.stringValue
            finished = true
            parent.onSubmit()
        }

        private func finish(_ control: NSControl, submit: Bool) {
            guard !finished else { return }
            if parent.style == .inline {
                finished = true
                // Give the keyboard back to the list before the field goes away.
                var view: NSView? = control.superview
                while let v = view, !(v is NSTableView) { view = v.superview }
                if let table = view { table.window?.makeFirstResponder(table) }
            }
            parent.text = (control as? NSTextField)?.stringValue ?? parent.text
            submit ? parent.onSubmit() : parent.onCancel()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.stringValue = text
        field.initialSelection = selection
        field.delegate = context.coordinator
        field.font = font
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.lineBreakMode = .byClipping
        field.focusRingType = .exterior
        switch style {
        case .inline:
            field.isBezeled = false
            field.isBordered = true
            field.drawsBackground = true
            field.backgroundColor = .textBackgroundColor
        case .sheet:
            field.isBezeled = true
            field.bezelStyle = .roundedBezel
        }
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        if field.currentEditor() == nil, field.stringValue != text { field.stringValue = text }
    }
}

/// The list's inline rename box: starts with the current name, base name selected.
struct InlineRenameField: View {
    let item: FileItem
    let onCommit: (String) -> Void
    let onCancel: () -> Void
    @State private var text: String

    init(item: FileItem, onCommit: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.item = item
        self.onCommit = onCommit
        self.onCancel = onCancel
        _text = State(initialValue: item.name)
    }

    var body: some View {
        NameTextField(
            text: $text,
            selection: renameSelection(for: item.name, isFolder: item.isBrowsable),
            style: .inline,
            font: .systemFont(ofSize: 13, weight: item.expandable ? .bold : .regular),
            commitOnBlur: true,
            onSubmit: { onCommit(text) },
            onCancel: onCancel)
        .frame(height: 17)
    }
}

/// Finder-style "click the name of the selected item to rename it": a single click on the Name
/// column of the row that is already the only selected row starts an inline rename, once the
/// double-click interval has passed without a second click, drag, key press or scroll.
struct OutlineClickToRename: NSViewRepresentable {
    /// Where the name text starts in the Name cell for a row (after indentation, triangle and icon),
    /// so clicks on the disclosure triangle or icon don't rename.
    let nameOffset: (Int) -> CGFloat
    let onRename: (Int) -> Void

    final class Probe: NSView {
        var nameOffset: (Int) -> CGFloat = { _ in 0 }
        var onRename: (Int) -> Void = { _ in }
        private var monitor: Any?
        private weak var outline: NSOutlineView?
        private var candidateRow = -1
        private var downPoint = NSPoint.zero
        private var work: DispatchWorkItem?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                stop()
            } else {
                DispatchQueue.main.async { [weak self] in self?.start() }
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        private func start() {
            outline = nearestOutlineView(from: self)
            guard monitor == nil, outline != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown, .scrollWheel]) { [weak self] event in
                self?.handle(event)
                return event
            }
        }

        private func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            cancel()
        }

        private func cancel() {
            work?.cancel()
            work = nil
            candidateRow = -1
        }

        private func handle(_ event: NSEvent) {
            switch event.type {
            case .leftMouseDown:
                cancel()
                outline = nearestOutlineView(from: self)
                guard let outline, event.window === outline.window, event.clickCount == 1,
                      event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty else { return }
                let point = outline.convert(event.locationInWindow, from: nil)
                guard outline.visibleRect.contains(point) else { return }
                let row = outline.row(at: point), column = outline.column(at: point)
                guard row >= 0, column >= 0, outline.tableColumns[column].title == "Name",
                      outline.selectedRowIndexes == IndexSet(integer: row) else { return }
                let cell = outline.frameOfCell(atColumn: column, row: row)
                guard point.x >= cell.minX + nameOffset(row) else { return }
                candidateRow = row
                downPoint = event.locationInWindow
            case .leftMouseDragged:
                if candidateRow >= 0, hypot(event.locationInWindow.x - downPoint.x, event.locationInWindow.y - downPoint.y) > 3 {
                    candidateRow = -1
                }
            case .leftMouseUp:
                let row = candidateRow
                candidateRow = -1
                guard row >= 0 else { return }
                let item = DispatchWorkItem { [weak self] in
                    guard let self, let outline = self.outline, outline.selectedRowIndexes == IndexSet(integer: row) else { return }
                    self.onRename(row)
                }
                work = item
                DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval + 0.05, execute: item)
            default:
                cancel()
            }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.nameOffset = nameOffset
        probe.onRename = onRename
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) {
        probe.nameOffset = nameOffset
        probe.onRename = onRename
    }
}

/// The list (outline view) that `view` sits behind: among the outline views under the closest
/// ancestor that has any, the one whose on-screen frame overlaps `view` the most. (In the dual
/// browser both panes' lists can share that ancestor, so the first one found isn't always ours.)
func nearestOutlineView(from view: NSView) -> NSOutlineView? {
    func collect(_ v: NSView, into list: inout [NSOutlineView]) {
        if let o = v as? NSOutlineView { list.append(o); return }
        for s in v.subviews { collect(s, into: &list) }
    }
    let mine = view.convert(view.bounds, to: nil)
    var ancestor = view.superview
    while let a = ancestor {
        var found: [NSOutlineView] = []
        collect(a, into: &found)
        if !found.isEmpty {
            func frame(_ o: NSOutlineView) -> NSRect {
                let v: NSView = o.enclosingScrollView ?? o
                return v.convert(v.bounds, to: nil)
            }
            func overlap(_ o: NSOutlineView) -> CGFloat {
                let r = frame(o).intersection(mine)
                return r.isNull ? 0 : r.width * r.height
            }
            func distance(_ o: NSOutlineView) -> CGFloat {
                hypot(frame(o).midX - mine.midX, frame(o).midY - mine.midY)
            }
            return found.max { a, b in
                overlap(a) != overlap(b) ? overlap(a) < overlap(b) : distance(a) > distance(b)
            }
        }
        ancestor = a.superview
    }
    return nil
}
