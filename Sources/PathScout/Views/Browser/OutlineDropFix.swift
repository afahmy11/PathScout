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

/// Handles file drops on the list view itself, in front of SwiftUI's outline data source.
///
/// SwiftUI's Table accepted a drop only when AppKit proposed "on row" (not near a row's edges) and
/// answered with an operation that drags started inside the list don't allow, so dropping a file
/// onto a folder usually did nothing. For drags carrying file URLs this proxy decides the target from
/// the row under the pointer, returns an operation the drag allows, and performs the move/copy
/// itself. Every other data-source call is forwarded to SwiftUI unchanged.
final class DropRetargetingDataSource: NSObject, NSOutlineViewDataSource {
    let original: NSObject
    var targetForRow: (Int) -> ListDropTarget?
    var currentFolder: () -> URL
    var perform: ([URL], URL) -> Bool
    private var pending: URL?

    init(original: NSObject, targetForRow: @escaping (Int) -> ListDropTarget?,
         currentFolder: @escaping () -> URL, perform: @escaping ([URL], URL) -> Bool) {
        self.original = original
        self.targetForRow = targetForRow
        self.currentFolder = currentFolder
        self.perform = perform
    }

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || original.responds(to: aSelector)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        original.responds(to: aSelector) ? original : nil
    }

    private var forwardee: NSOutlineViewDataSource? { original as? NSOutlineViewDataSource }

    static func fileURLs(from info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return (urls ?? []).map(\.normalizedFileURL)
    }

    /// The operation to show: move on the same volume, copy across volumes or with ⌥, limited to what
    /// the drag source allows (drags started in the list may only allow copy/generic).
    static func operation(for urls: [URL], into folder: URL, allowed mask: NSDragOperation) -> NSDragOperation {
        let wantsCopy = NSEvent.modifierFlags.contains(.option) || !(urls.first.map { FileOps.sameVolume($0, folder) } ?? true)
        let preferred: [NSDragOperation] = wantsCopy ? [.copy, .generic, .move] : [.move, .generic, .copy]
        return preferred.first { mask.contains($0) } ?? (mask.isEmpty ? [] : .generic)
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
                     proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        let urls = Self.fileURLs(from: info)
        guard !urls.isEmpty else {
            pending = nil
            return forwardee?.outlineView?(outlineView, validateDrop: info, proposedItem: item, proposedChildIndex: index) ?? []
        }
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

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        let urls = Self.fileURLs(from: info)
        guard !urls.isEmpty, let folder = pending else {
            return forwardee?.outlineView?(outlineView, acceptDrop: info, item: item, childIndex: index) ?? false
        }
        pending = nil
        return perform(urls, folder)
    }
}

/// Invisible helper placed behind a list view: finds that list's outline view and installs
/// `DropRetargetingDataSource` in front of SwiftUI's data source (once).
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
            guard let outline = nearestOutlineView() else { return }
            if let proxy = outline.dataSource as? DropRetargetingDataSource {
                proxy.targetForRow = targetForRow
                proxy.currentFolder = currentFolder
                proxy.perform = perform
                return
            }
            guard let original = outline.dataSource as? NSObject else { return }
            let proxy = DropRetargetingDataSource(original: original, targetForRow: targetForRow,
                                                  currentFolder: currentFolder, perform: perform)
            // Make sure the list accepts file drags at all.
            outline.registerForDraggedTypes(outline.registeredDraggedTypes + [.fileURL])
            // NSOutlineView holds its data source weakly, so the outline view keeps the proxy alive.
            objc_setAssociatedObject(outline, &Probe.proxyKey, proxy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            outline.dataSource = proxy
        }

        private static var proxyKey: UInt8 = 0

        /// The outline view sharing the closest ancestor with this probe (each pane has its own list).
        private func nearestOutlineView() -> NSOutlineView? {
            func find(_ v: NSView) -> NSOutlineView? {
                if let o = v as? NSOutlineView { return o }
                for s in v.subviews { if let o = find(s) { return o } }
                return nil
            }
            var ancestor = superview
            while let a = ancestor {
                if let found = find(a) { return found }
                ancestor = a.superview
            }
            return nil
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
