import AppKit
import ObjectiveC
import SwiftUI

/// Where a drop over the list goes.
struct ListDropTarget {
    /// Folder the items go into.
    let folder: URL
    /// Highlight the row itself (a folder or folder alias) rather than the whole list.
    let highlightsRow: Bool
}

/// Decides and performs file drops on the list view.
///
/// SwiftUI's Table accepted a drop only when AppKit proposed "on row" (not near a row's edges) and
/// answered with an operation that drags started inside the list don't allow, so dropping a file
/// onto a folder usually did nothing. For drags carrying file URLs this handler picks the target from
/// the row under the pointer, returns an operation the drag allows, and performs the move/copy itself.
/// Other drags go to SwiftUI unchanged.
final class ListDropHandler {
    var targetForRow: (Int) -> ListDropTarget?
    var currentFolder: () -> URL
    var perform: ([URL], URL) -> Bool
    private var pending: URL?

    init(targetForRow: @escaping (Int) -> ListDropTarget?, currentFolder: @escaping () -> URL,
         perform: @escaping ([URL], URL) -> Bool) {
        self.targetForRow = targetForRow
        self.currentFolder = currentFolder
        self.perform = perform
    }

    static func fileURLs(from info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return InternalDrag.originals(urls ?? []).map(\.normalizedFileURL)
    }

    /// The operation to show: move on the same volume, copy across volumes or with ⌥, limited to what
    /// the drag source allows (drags started in the list may only allow copy/generic).
    static func operation(for urls: [URL], into folder: URL, allowed mask: NSDragOperation) -> NSDragOperation {
        let wantsCopy = NSEvent.modifierFlags.contains(.option) || !(urls.first.map { FileOps.sameVolume($0, folder) } ?? true)
        let preferred: [NSDragOperation] = wantsCopy ? [.copy, .generic, .move] : [.move, .generic, .copy]
        return preferred.first { mask.contains($0) } ?? (mask.isEmpty ? [] : .generic)
    }

    /// nil: not a file drag, let SwiftUI handle it.
    func validate(_ outlineView: NSOutlineView, _ info: NSDraggingInfo) -> NSDragOperation? {
        let urls = Self.fileURLs(from: info)
        guard !urls.isEmpty else { pending = nil; return nil }
        let row = outlineView.row(at: outlineView.convert(info.draggingLocation, from: nil))
        let target = row >= 0 ? targetForRow(row) : nil
        let folder = target?.folder ?? currentFolder()
        if let target, target.highlightsRow, let rowItem = outlineView.item(atRow: row) {
            outlineView.setDropItem(rowItem, dropChildIndex: NSOutlineViewDropOnItemIndex)
        } else {
            outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
        }
        // Nothing to do: every item is already in that folder, or is the folder itself.
        let dest = folder.standardizedFileURL.path
        let useful = urls.contains { u in
            u.standardizedFileURL.path != dest && u.deletingLastPathComponent().standardizedFileURL.path != dest
        }
        guard useful else { pending = nil; return [] }
        pending = folder
        return Self.operation(for: urls, into: folder, allowed: info.draggingSourceOperationMask)
    }

    /// nil: not a file drag, let SwiftUI handle it.
    func accept(_ info: NSDraggingInfo) -> Bool? {
        let urls = Self.fileURLs(from: info)
        guard !urls.isEmpty, let folder = pending else { return nil }
        pending = nil
        return perform(urls, folder)
    }
}

/// Routes one outline view's drop validation and acceptance through a `ListDropHandler`.
///
/// SwiftUI's data source must stay the outline view's data source: Table finds the row under a
/// right-click (and so its context menu) through it, so replacing it with a proxy object breaks
/// right-click. Instead this gives that one data-source object its own subclass (like KVO does)
/// that overrides just the two drop methods and calls the original implementation for other drags.
enum OutlineDropHook {
    private static var handlerKey: UInt8 = 0
    private static let validateSel = #selector(NSOutlineViewDataSource.outlineView(_:validateDrop:proposedItem:proposedChildIndex:))
    private static let acceptSel = #selector(NSOutlineViewDataSource.outlineView(_:acceptDrop:item:childIndex:))

    private typealias ValidateIMP = @convention(c) (AnyObject, Selector, NSOutlineView, NSDraggingInfo, AnyObject?, Int) -> UInt
    private typealias AcceptIMP = @convention(c) (AnyObject, Selector, NSOutlineView, NSDraggingInfo, AnyObject?, Int) -> Bool

    static func handler(of dataSource: AnyObject) -> ListDropHandler? {
        objc_getAssociatedObject(dataSource, &handlerKey) as? ListDropHandler
    }

    /// Returns false if the data source can't be hooked.
    @discardableResult
    static func install(on dataSource: NSObject, handler: ListDropHandler) -> Bool {
        objc_setAssociatedObject(dataSource, &handlerKey, handler, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        let current: AnyClass = object_getClass(dataSource)!
        if NSStringFromClass(current).hasPrefix("PathScoutDrop_") { return true }
        guard let hooked = subclass(of: current) else { return false }
        object_setClass(dataSource, hooked)
        return true
    }

    private static func subclass(of base: AnyClass) -> AnyClass? {
        let name = "PathScoutDrop_" + NSStringFromClass(base)
        if let existing = NSClassFromString(name) { return existing }
        guard let cls = objc_allocateClassPair(base, name, 0) else { return nil }

        let baseValidate = class_getMethodImplementation(base, validateSel)
        let baseAccept = class_getMethodImplementation(base, acceptSel)
        let baseHasValidate = class_getInstanceMethod(base, validateSel) != nil
        let baseHasAccept = class_getInstanceMethod(base, acceptSel) != nil

        let validate: @convention(block) (AnyObject, NSOutlineView, NSDraggingInfo, AnyObject?, Int) -> UInt = { me, outline, info, item, index in
            if let op = handler(of: me)?.validate(outline, info) { return op.rawValue }
            guard baseHasValidate, let imp = baseValidate else { return 0 }
            return unsafeBitCast(imp, to: ValidateIMP.self)(me, validateSel, outline, info, item, index)
        }
        let accept: @convention(block) (AnyObject, NSOutlineView, NSDraggingInfo, AnyObject?, Int) -> Bool = { me, outline, info, item, index in
            if let done = handler(of: me)?.accept(info) { return done }
            guard baseHasAccept, let imp = baseAccept else { return false }
            return unsafeBitCast(imp, to: AcceptIMP.self)(me, acceptSel, outline, info, item, index)
        }
        // Type encodings: NSDragOperation (unsigned long) / BOOL, self, _cmd, 3 objects, NSInteger.
        class_addMethod(cls, validateSel, imp_implementationWithBlock(validate), "Q@:@@@q")
        class_addMethod(cls, acceptSel, imp_implementationWithBlock(accept), "B@:@@@q")
        objc_registerClassPair(cls)
        return cls
    }
}

/// Invisible helper placed behind a list view: finds that list's outline view and hooks its drops
/// (see `OutlineDropHook`).
struct OutlineDropFixer: NSViewRepresentable {
    let targetForRow: (Int) -> ListDropTarget?
    let currentFolder: () -> URL
    let perform: ([URL], URL) -> Bool

    final class Probe: NSView {
        var targetForRow: (Int) -> ListDropTarget? = { _ in nil }
        var currentFolder: () -> URL = { URL(fileURLWithPath: NSHomeDirectory()) }
        var perform: ([URL], URL) -> Bool = { _, _ in false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.install() }
        }

        func install() {
            guard !CommandLine.arguments.contains("--no-drop-fix"), let outline = nearestOutlineView(from: self),
                  let dataSource = outline.dataSource as? NSObject else { return }
            if let handler = OutlineDropHook.handler(of: dataSource) {
                handler.targetForRow = targetForRow
                handler.currentFolder = currentFolder
                handler.perform = perform
                return
            }
            let handler = ListDropHandler(targetForRow: targetForRow, currentFolder: currentFolder, perform: perform)
            guard OutlineDropHook.install(on: dataSource, handler: handler) else { return }
            // Make sure the list accepts file drags at all.
            if !outline.registeredDraggedTypes.contains(.fileURL) {
                outline.registerForDraggedTypes(outline.registeredDraggedTypes + [.fileURL])
            }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        configure(probe)
        return probe
    }

    private func configure(_ probe: Probe) {
        probe.targetForRow = targetForRow
        probe.currentFolder = currentFolder
        probe.perform = perform
    }

    func updateNSView(_ probe: Probe, context: Context) {
        configure(probe)
        DispatchQueue.main.async { probe.install() }
    }
}
