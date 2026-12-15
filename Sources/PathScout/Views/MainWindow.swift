import AppKit
import SwiftUI

/// Holds the window's model and creates it on first use. `@State` evaluates its initial
/// value every time SwiftUI recreates the view, keeping only the first: `@State var model =
/// WindowModel()` built and threw away a whole model (session, tabs, folder loads, watchers)
/// on every scene update. Built inside the scene's update, those throwaway tabs' reads were
/// tracked by the scene, so their folder loads finishing triggered the next scene update:
/// an endless loop, plus stray session saves. The box is cheap to throw away.
@MainActor
private final class WindowModelBox {
    lazy var model = WindowModel()
}

struct MainWindowView: View {
    @State private var box = WindowModelBox()
    private var model: WindowModel { box.model }

    var body: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { model.showSidebar ? .all : .detailOnly },
            set: { model.showSidebar = $0 != .detailOnly })
        ) {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 170, ideal: 220, max: 480)
        } detail: {
            WorkspaceView(model: model)
        }
        .navigationTitle(model.activeTab.title)
        .navigationSubtitle(model.activeTab.url.tildePath)
        .toolbar { MainToolbar(model: model) }
        .focusedSceneValue(\.windowModel, model)
        .sheet(item: Bindable(model).sheet) { sheet in
            ToolSheetView(model: model, sheet: sheet)
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.alertMessage != nil },
            set: { if !$0 { model.alertMessage = nil } })
        ) {
            Button("OK", role: .cancel) { model.alertMessage = nil }
        } message: {
            Text(model.alertMessage ?? "")
        }
        .background(WindowAccessor { model.attach($0) })
        .frame(minWidth: 760, minHeight: 460)
    }
}

/// Everything right of the sidebar: bookmarks bar, browsers and shelves.
struct WorkspaceView: View {
    @Bindable var model: WindowModel

    var body: some View {
        VStack(spacing: 0) {
            if model.showBookmarksBar {
                BookmarksBar(model: model)
                Divider()
            }
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    // Split views size themselves from their children's ideal widths,
                    // so pin the browser area to exactly the space it is offered.
                    BrowserArea(model: model)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                    if model.showBottomShelf {
                        SplitHandle(axis: .vertical, size: $model.bottomShelfHeight, range: 100...700)
                        ShelfSlot(model: model, module: $model.bottomModule, placement: .bottom)
                            .frame(height: model.bottomShelfHeight)
                    }
                }
                .frame(minWidth: 420)

                if model.showRightShelf {
                    SplitHandle(axis: .horizontal, size: $model.rightShelfWidth, range: 220...640)
                    VSplitView {
                        ShelfSlot(model: model, module: $model.rightTopModule, placement: .right)
                            .frame(minHeight: 150, maxHeight: .infinity)
                        ShelfSlot(model: model, module: $model.rightBottomModule, placement: .right)
                            .frame(minHeight: 150, maxHeight: .infinity)
                    }
                    .frame(width: model.rightShelfWidth)
                }
            }
        }
    }
}

/// A 1pt divider with a wider invisible grab area that resizes the shelf after it.
struct SplitHandle: View {
    enum Axis { case horizontal, vertical }

    let axis: Axis
    @Binding var size: CGFloat
    let range: ClosedRange<CGFloat>
    @State private var startSize: CGFloat?

    var body: some View {
        let vertical = axis == .vertical
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: vertical ? nil : 1, height: vertical ? 1 : nil)
            .overlay(
                Color.clear
                    .frame(width: vertical ? nil : 9, height: vertical ? 9 : nil)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { (vertical ? NSCursor.resizeUpDown : NSCursor.resizeLeftRight).push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let start = startSize ?? size
                                if startSize == nil { startSize = size }
                                let delta = vertical ? -value.translation.height : -value.translation.width
                                size = min(max(start + delta, range.lowerBound), range.upperBound)
                            }
                            .onEnded { _ in startSize = nil }
                    )
            )
            .zIndex(1)
    }
}

struct BrowserArea: View {
    @Bindable var model: WindowModel

    var body: some View {
        GeometryReader { geo in
            if model.dualPane {
                let vertical = model.verticalSplit
                let total = vertical ? geo.size.height : geo.size.width
                let first = min(max(total * model.splitFraction, 160), max(160, total - 160)).rounded()
                if vertical {
                    VStack(spacing: 0) {
                        PaneView(model: model, index: 0)
                            .frame(width: geo.size.width, height: first)
                        FractionHandle(vertical: true, fraction: $model.splitFraction, total: total)
                        PaneView(model: model, index: 1)
                            .frame(width: geo.size.width, height: max(0, total - first - 1))
                    }
                } else {
                    HStack(spacing: 0) {
                        PaneView(model: model, index: 0)
                            .frame(width: first, height: geo.size.height)
                        FractionHandle(vertical: false, fraction: $model.splitFraction, total: total)
                        PaneView(model: model, index: 1)
                            .frame(width: max(0, total - first - 1), height: geo.size.height)
                    }
                }
            } else {
                PaneView(model: model, index: 0)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }
}

/// Divider between the two browser panes; dragging changes the split fraction.
struct FractionHandle: View {
    let vertical: Bool
    @Binding var fraction: CGFloat
    let total: CGFloat
    @State private var start: CGFloat?

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: vertical ? nil : 1, height: vertical ? 1 : nil)
            .overlay(
                Color.clear
                    .frame(width: vertical ? nil : 9, height: vertical ? 9 : nil)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { (vertical ? NSCursor.resizeUpDown : NSCursor.resizeLeftRight).push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                if start == nil { start = fraction }
                                let delta = (vertical ? value.translation.height : value.translation.width) / max(total, 1)
                                fraction = min(max((start ?? fraction) + delta, 0.15), 0.85)
                            }
                            .onEnded { _ in start = nil }
                    )
                    .onTapGesture(count: 2) { fraction = 0.5 }
            )
            .zIndex(1)
    }
}

struct MainToolbar: ToolbarContent {
    let model: WindowModel

    var body: some ToolbarContent {
        let tab = model.activeTab
        ToolbarItemGroup(placement: .navigation) {
            Button { tab.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                .disabled(tab.backStack.isEmpty)
                .help("Back")
            Button { tab.goForward() } label: { Label("Forward", systemImage: "chevron.right") }
                .disabled(tab.forwardStack.isEmpty)
                .help("Forward")
            Button { tab.goUp() } label: { Label("Enclosing Folder", systemImage: "arrow.turn.left.up") }
                .disabled(!tab.canGoUp)
                .help("Enclosing Folder")
        }

        ToolbarItem(placement: .principal) {
            Picker("View", selection: Binding(get: { tab.viewMode }, set: { model.setViewMode($0) })) {
                ForEach(ViewMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.symbol).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .help("View As")
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.promptNewFolder() } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                .help("New Folder")

            Button { model.trash() } label: { Label("Delete", systemImage: "trash") }
                .disabled(!model.hasSelection)
                .help("Move the selected items to the Trash (⌘⌫)")

            Menu {
                Button("Batch Rename…") { model.openBatchRename() }
                Button("Compare / Synchronize Folders…") { model.openCompare() }
                Button("Find Duplicates…") { model.openFindDuplicates() }
                Button("Directory Listing…") { model.openDirectoryListing() }
                Divider()
                Button("Go to Folder…") { model.sheet = .goToFolder }
                Button("Select by Pattern…") { model.sheet = .selectPattern }
                Divider()
                Button("Open in Terminal") { model.openInTerminal() }
                Button("Reveal in Finder") { model.revealInFinder() }
            } label: {
                Label("Tools", systemImage: "wrench.and.screwdriver")
            }
            .help("Tools")

            Toggle(isOn: Binding(get: { model.activeTab.showHidden }, set: { model.setShowHidden($0) })) {
                Label("Hidden Files", systemImage: model.activeTab.showHidden ? "eye" : "eye.slash")
            }
            .help("Show Hidden Files")

            Toggle(isOn: Binding(get: { model.dualPane }, set: { _ in model.toggleDual() })) {
                Label("Dual Browser", systemImage: "rectangle.split.2x1")
            }
            .help("Dual Browser")

            Button { model.swapPanes() } label: { Label("Swap Panes", systemImage: "arrow.left.arrow.right") }
                .disabled(!model.dualPane)
                .help("Swap Panes")

            Toggle(isOn: Binding(get: { model.showBottomShelf }, set: { model.showBottomShelf = $0 })) {
                Label("Bottom Shelf", systemImage: "rectangle.bottomthird.inset.filled")
            }
            .help("Bottom Shelf")

            Toggle(isOn: Binding(get: { model.showRightShelf }, set: { model.showRightShelf = $0 })) {
                Label("Right Shelf", systemImage: "sidebar.right")
            }
            .help("Right Shelf")
        }
    }
}

/// Hands the hosting NSWindow to the model once the view is in a window.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    final class Probe: NSView {
        var onWindow: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let v = Probe()
        v.onWindow = onWindow
        return v
    }

    func updateNSView(_ nsView: Probe, context: Context) {}
}
