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
