import AppKit
import ObjectiveC

/// `--test-drop <source> <target row|-> <on|above|empty> [copy|every]` simulates a drag and drop in
/// the list view by calling the table's drop data-source methods with a synthetic NSDraggingInfo,
/// then reports whether the file moved. `<source>` is either an absolute path (a drag from another
/// app, written as a file URL) or the name of a row in the list, whose drag data comes from the
/// list's own drag source (as when dragging a row with the mouse). The optional last argument sets
/// the operations the drag source allows (default: copy only, like drags started inside the list).
@MainActor
enum DebugDrop {
    final class FakeDrag: NSObject, NSDraggingInfo {
        let pasteboard: NSPasteboard
        let window: NSWindow?
        let location: NSPoint
        let mask: NSDragOperation

        init(writers: [NSPasteboardWriting], window: NSWindow?, location: NSPoint, mask: NSDragOperation) {
            pasteboard = NSPasteboard.withUniqueName()
            pasteboard.clearContents()
            pasteboard.writeObjects(writers)
            self.window = window
            self.location = location
            self.mask = mask
        }

        var draggingDestinationWindow: NSWindow? { window }
        var draggingSourceOperationMask: NSDragOperation { mask }
        var draggingLocation: NSPoint { location }
        var draggedImageLocation: NSPoint { location }
        var draggedImage: NSImage? { nil }
        var draggingPasteboard: NSPasteboard { pasteboard }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 4242 }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination: Bool = false
        var numberOfValidItemsForDrop: Int = 1
        func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                    classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
            guard let items = pasteboard.readObjects(forClasses: classArray, options: searchOptions) else { return }
            var stop: ObjCBool = false
            for (i, item) in items.enumerated() {
                block(NSDraggingItem(pasteboardWriter: item as! NSPasteboardWriting), i, &stop)
                if stop.boolValue { break }
            }
        }
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func resetSpringLoading() {}
    }

    static func run(source: String, targetName: String, mode: String, maskName: String, model: WindowModel) {
        func findTable(_ v: NSView) -> NSOutlineView? {
            if let t = v as? NSOutlineView { return t }
            for s in v.subviews { if let t = findTable(s) { return t } }
            return nil
        }
        guard let window = model.window, let root = window.contentView, let outline = findTable(root), let ds = outline.dataSource else {
            print("test-drop: no list outline view"); exit(1)
        }
        print("test-drop: data source \(type(of: ds))")
        // Which drag-related methods does SwiftUI's outline class override itself?
        var count: UInt32 = 0
        if let methods = class_copyMethodList(type(of: outline), &count) {
            let names = (0..<Int(count)).map { NSStringFromSelector(method_getName(methods[$0])) }
                .filter { $0.lowercased().contains("drag") || $0.lowercased().contains("drop") }
            print("test-drop: \(type(of: outline)) overrides: \(names.sorted())")
            free(methods)
        }
        let rows = model.activeTab.listRows
        let mask: NSDragOperation = maskName == "every" ? .every : .copy

        // Drag data: from the list's own drag source for a row, or a plain file URL for an outside drag.
        let sourceURL: URL
        var writers: [NSPasteboardWriting] = []
        if source.hasPrefix("/") {
            sourceURL = URL(fileURLWithPath: source)
            writers = [sourceURL as NSURL]
        } else {
            guard let r = rows.firstIndex(where: { $0.name == source }) else { print("test-drop: no source row \(source)"); exit(1) }
            sourceURL = rows[r].url
            if let writer = ds.outlineView?(outline, pasteboardWriterForItem: outline.item(atRow: r) as Any) {
                writers = [writer]
                print("test-drop: list drag writer \(type(of: writer)) types \(writer.writableTypes(for: NSPasteboard.general).map(\.rawValue))")
            } else {
                print("test-drop: list gave no drag writer; using file URL")
                writers = [sourceURL as NSURL]
            }
        }

        let point: NSPoint
        var row = -1
        if mode == "empty" {
            let last = outline.rect(ofRow: max(rows.count - 1, 0))
            point = outline.convert(NSPoint(x: last.midX, y: last.maxY + 40), to: nil)
        } else {
            guard let r = rows.firstIndex(where: { $0.name == targetName }) else { print("test-drop: no target row \(targetName)"); exit(1) }
            row = r
            let rect = outline.rect(ofRow: r)
            point = outline.convert(NSPoint(x: rect.midX, y: mode == "on" ? rect.midY : rect.minY + 1), to: nil)
        }
        let info = FakeDrag(writers: writers, window: window, location: point, mask: mask)
        let item: Any? = (mode == "on" && row >= 0) ? outline.item(atRow: row) : nil
        let index = mode == "on" ? NSOutlineViewDropOnItemIndex : max(row, 0)
        let validated = ds.outlineView?(outline, validateDrop: info, proposedItem: item, proposedChildIndex: index) ?? []
        let allowed = !validated.intersection(mask).isEmpty
        let accepted = allowed ? (ds.outlineView?(outline, acceptDrop: info, item: item, childIndex: index) ?? false) : false
        print("test-drop: mask=\(maskName) validate=\(validated.rawValue) allowedByMask=\(allowed) accept=\(accepted)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let moved = !FileManager.default.fileExists(atPath: sourceURL.path)
            print("test-drop: \(sourceURL.lastPathComponent) \(moved ? "MOVED" : "NOT moved")")
            fflush(stdout)
            exit(0)
        }
    }
}

/// `--test-menu <row name>` right-clicks a list row (a synthetic event sent through the outline
/// view's `menu(for:)`) and prints the context menu it gets back.
@MainActor
enum DebugMenu {
    static func run(rowName: String, model: WindowModel) {
        func findTable(_ v: NSView) -> NSOutlineView? {
            if let t = v as? NSOutlineView { return t }
            for s in v.subviews { if let t = findTable(s) { return t } }
            return nil
        }
        guard let window = model.window, let root = window.contentView, let outline = findTable(root) else {
            print("test-menu: no list outline view"); exit(1)
        }
        print("test-menu: data source \(type(of: outline.dataSource as Any)) delegate \(type(of: outline.delegate as Any))")
        // "a,b,c" selects those rows first and right-clicks the first (a multi-item menu).
        let names = rowName.split(separator: ",").map(String.init)
        let tab = model.activeTab
        guard let r = tab.listRows.firstIndex(where: { $0.name == names[0] }) else {
            print("test-menu: no row \(rowName)"); exit(1)
        }
        if names.count > 1 {
            tab.selection = Set(tab.listRows.filter { names.contains($0.name) }.map(\.url))
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        }
        let rect = outline.rect(ofRow: r)
        let point = outline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { exit(1) }
        let menu = outline.menu(for: event)
        menu?.update()
        print("test-menu: \(menu.map { "\($0.items.count) items: " + $0.items.map { $0.isSeparatorItem ? "—" : $0.title }.joined(separator: " | ") } ?? "NO MENU")")
        if let sub = menu?.items.first(where: { $0.title == "Open With" })?.submenu {
            sub.update()
            print("test-menu: Open With: " + sub.items.map { $0.isSeparatorItem ? "—" : $0.title }.joined(separator: " | "))
        }
        fflush(stdout)
        exit(0)
    }
}

/// `--test-rename <row name> <click|unselected-click|double-click|key> <new base name>` starts a
/// rename the way a user would (real mouse events through the event queue, or the Return-key
/// command), prints what the field selected, types the new base name and presses Return.
@MainActor
enum DebugRename {
    static func run(rowName: String, how: String, newBase: String, model: WindowModel) {
        func findTable(_ v: NSView) -> NSOutlineView? {
            if let t = v as? NSOutlineView { return t }
            for s in v.subviews { if let t = findTable(s) { return t } }
            return nil
        }
        let tab = model.activeTab
        guard let window = model.window, let root = window.contentView, let outline = findTable(root),
              let r = tab.listRows.firstIndex(where: { $0.name == rowName }) else { print("test-rename: setup failed"); exit(1) }
        let url = tab.listRows[r].url
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(outline)
        tab.selection = how == "unselected-click" ? [] : [url]

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            MainActor.assumeIsolated {
                if how == "key" {
                    model.beginRename()
                } else {
                    let col = outline.tableColumns.firstIndex { $0.title == "Name" } ?? 0
                    let cell = outline.frameOfCell(atColumn: col, row: r)
                    let p = outline.convert(NSPoint(x: cell.minX + 70, y: cell.midY), to: nil)
                    let clicks = how == "double-click" ? 2 : 1
                    for n in 1...clicks {
                        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                            if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1) {
                                NSApp.postEvent(e, atStart: false)
                            }
                        }
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval + 1.0) {
                    MainActor.assumeIsolated {
                        let editing = tab.renamingURL != nil
                        print("test-rename: \(how) → renaming=\(editing)")
                        guard editing, let editor = window.firstResponder as? NSTextView else {
                            if editing { print("test-rename: field has no keyboard focus (\(type(of: window.firstResponder as Any)))") }
                            fflush(stdout); exit(0)
                        }
                        print("test-rename: selected “\((editor.string as NSString).substring(with: editor.selectedRange()))” of “\(editor.string)”")
                        if newBase == "<hold>" { return }   // leave the field open (for --snapshot)
                        if newBase == "<esc>" {
                            editor.insertText("typed-then-cancelled", replacementRange: editor.selectedRange())
                            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
                        } else {
                            editor.insertText(newBase, replacementRange: editor.selectedRange())
                            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            MainActor.assumeIsolated {
                                let names = (try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)) ?? []
                                print("test-rename: folder now has \(names.sorted()); selected \(tab.selection.map(\.lastPathComponent)); list focused=\(window.firstResponder === outline)")
                                fflush(stdout); exit(0)
                            }
                        }
                    }
                }
            }
        }
    }
}

extension DebugDrop {
    /// `--test-view-drop <source row> <target folder>`: drops a row's own drag data onto a folder in
    /// the icon or column view, through the SwiftUI view that accepts drops there.
    static func runOnView(source: String, targetName: String, model: WindowModel) {
        let tab = model.activeTab
        guard let window = model.window, let root = window.contentView,
              let src = tab.displayed.first(where: { $0.name == source }) else { print("test-view-drop: setup failed"); exit(1) }
        // Find the target folder's icon by its accessibility label/text.
        func find(_ v: NSView) -> NSView? {
            if (v.accessibilityLabel() ?? "") == targetName || (v as? NSTextField)?.stringValue == targetName { return v }
            for c in v.subviews { if let f = find(c) { return f } }
            return nil
        }
        var point: NSPoint?
        if let label = find(root) {
            point = label.convert(NSPoint(x: label.bounds.midX, y: label.bounds.midY), to: nil)
        }
        if point == nil, let p = CommandLine.arguments.firstIndex(of: "--at").map({ CommandLine.arguments[$0 + 1] }) {
            let xy = p.split(separator: ",").compactMap { Double($0) }
            point = NSPoint(x: xy[0], y: root.bounds.height - xy[1])
        }
        guard let point else { print("test-view-drop: target not found; pass --at x,y (window points from top-left)"); exit(1) }
        // The deepest view under the point that accepts file drags (SwiftUI registers them on its
        // hosting views, which may sit above the window's content view).
        var candidates: [NSView] = []
        func collect(_ v: NSView) {
            if !v.registeredDraggedTypes.isEmpty, v.convert(v.bounds, to: nil).contains(point) { candidates.append(v) }
            v.subviews.forEach(collect)
        }
        collect(root.superview ?? root)
        print("test-view-drop: drop views \(candidates.map { "\(type(of: $0)) \($0.registeredDraggedTypes.count)" }) window \(type(of: window)) contentView \(type(of: root))")
        guard let dest = candidates.last, let target = dest as? NSDraggingDestination else { print("test-view-drop: no drop view"); exit(1) }
        let info = FakeDrag(writers: [src.url as NSURL], window: window, location: point, mask: .copy)
        let entered = target.draggingEntered?(info) ?? []
        let updated = target.draggingUpdated?(info) ?? entered
        let prepared = target.prepareForDragOperation?(info) ?? true
        let performed = target.performDragOperation?(info) ?? false
        target.concludeDragOperation?(info)
        print("test-view-drop: view \(type(of: dest)) entered=\(entered.rawValue) updated=\(updated.rawValue) prepared=\(prepared) performed=\(performed)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            print("test-view-drop: \(src.name) \(FileManager.default.fileExists(atPath: src.url.path) ? "still in place" : "MOVED")")
            fflush(stdout)
            exit(0)
        }
    }
}

/// `--test-cut <row> <folder row>`: selects the row, sends Cut (⌘X) through the responder chain,
/// opens the folder and sends Paste (⌘V), then reports whether the file moved.
@MainActor
enum DebugCut {
    static func run(rowName: String, folderName: String, model: WindowModel) {
        let tab = model.activeTab
        guard let window = model.window, let src = tab.displayed.first(where: { $0.name == rowName }),
              let folder = tab.displayed.first(where: { $0.name == folderName }) else { print("test-cut: setup failed"); exit(1) }
        func findTable(_ v: NSView) -> NSView? {
            if v is NSTableView || v is NSCollectionView { return v }
            for s in v.subviews { if let t = findTable(s) { return t } }
            return nil
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if let t = findTable(window.contentView!) { window.makeFirstResponder(t) }
        tab.selection = [src.url]
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let cut = NSApp.sendAction(Selector(("cut:")), to: nil, from: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let pb = NSPasteboard.general
                let urls = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
                print("test-cut: cut sent=\(cut) types=\(pb.types?.map(\.rawValue) ?? []) urls=\(urls.map(\.path))")
                tab.navigate(to: folder.browseURL)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    if let t = findTable(window.contentView!) { window.makeFirstResponder(t) }
                    let paste = NSApp.sendAction(Selector(("paste:")), to: nil, from: nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        let gone = !FileManager.default.fileExists(atPath: src.url.path)
                        let arrived = FileManager.default.fileExists(atPath: folder.browseURL.appendingPathComponent(src.name).path)
                        print("test-cut: paste sent=\(paste) original \(gone ? "removed" : "STILL THERE") copy in folder=\(arrived)")
                        fflush(stdout)
                        exit(0)
                    }
                }
            }
        }
    }
}
