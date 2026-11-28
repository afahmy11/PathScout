import AppKit
import SwiftUI

struct WindowModelKey: FocusedValueKey {
    typealias Value = WindowModel
}

extension FocusedValues {
    var windowModel: WindowModel? {
        get { self[WindowModelKey.self] }
        set { self[WindowModelKey.self] = newValue }
    }
}

private func functionKey(_ n: Int) -> KeyEquivalent {
    KeyEquivalent(Character(UnicodeScalar(UInt32(0xF703 + n))!))
}

struct AppCommands: Commands {
    @FocusedValue(\.windowModel) private var model

    private var hasSelection: Bool { model?.hasSelection ?? false }
    private var dual: Bool { model?.dualPane ?? false }

    var body: some Commands {
        // File
        CommandGroup(after: .newItem) {
            Button("New Tab") { model?.activePane.addTab() }
                .keyboardShortcut("t")
            Button("New Folder…") { model?.promptNewFolder() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New File…") { model?.promptNewFile() }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Button("New Folder with Selection") { model?.newFolderWithSelection() }
                .keyboardShortcut("n", modifiers: [.command, .control])
                .disabled(!hasSelection)
            Divider()
            Button("Open") { model?.openSelection() }
                .keyboardShortcut("o")
                .disabled(!hasSelection)
            Button("Open in New Tab") { model?.openInNewTab() }
                .keyboardShortcut("o", modifiers: [.command, .option])
            Button("Close Tab") { model?.closeTabOrWindow() }
                .keyboardShortcut("w")
            Divider()
            Button("Get Info") { model?.showInfo() }
                .keyboardShortcut("i")
            Button("Edit File") { model?.editSelection() }
                .keyboardShortcut("e", modifiers: [.command, .option])
                .disabled(!hasSelection)
            Button("Quick Look") { model?.quickLook() }
                .keyboardShortcut("y")
                .disabled(!hasSelection)
            Button("Rename…") { model?.beginRename() }
                .disabled(!hasSelection)
            Button("Duplicate") { model?.duplicate() }
                .keyboardShortcut("d")
                .disabled(!hasSelection)
            Button("Make Alias") { model?.makeAlias() }
                .keyboardShortcut("a", modifiers: [.command, .control])
                .disabled(!hasSelection)
            Button("Make Symbolic Link") { model?.makeSymlink() }
                .disabled(!hasSelection)
            Button("Compress") { model?.compress() }
                .disabled(!hasSelection)
            Button("Decompress") { model?.decompress() }
                .disabled(!hasSelection)
            Divider()
            Button("Move to Trash") { model?.trash() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(!hasSelection)
        }

        // Edit
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Copy Path") { model?.copyPath() }
                .keyboardShortcut("c", modifiers: [.command, .option])
            Button("Copy Contents") { model?.copyContents() }
                .keyboardShortcut("c", modifiers: [.command, .control])
                .disabled(!hasSelection)
            Button("Select All Items") { model?.selectAll() }
            Button("Deselect All") { model?.deselectAll() }
                .keyboardShortcut("a", modifiers: [.command, .option])
            Button("Invert Selection") { model?.invertSelection() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            Button("Select by Pattern…") { model?.sheet = .selectPattern }
                .keyboardShortcut("s", modifiers: [.command, .option])
            Divider()
            Button("Filter Folder") { model?.filterFocusRequest += 1 }
                .keyboardShortcut("f")
        }

        // View
        CommandGroup(before: .sidebar) {
            ForEach(Array(ViewMode.allCases.enumerated()), id: \.element) { i, mode in
                Toggle("as \(mode.title)", isOn: Binding(
                    get: { model?.activeTab.viewMode == mode },
                    set: { _ in model?.setViewMode(mode) }))
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
            }
            Divider()
            Toggle("Show Hidden Files", isOn: Binding(
                get: { model?.activeTab.showHidden ?? false },
                set: { model?.setShowHidden($0) }))
                .keyboardShortcut(".", modifiers: [.command, .shift])
            Toggle("Calculate Folder Sizes", isOn: Binding(
                get: { UserDefaults.standard.bool(forKey: Prefs.calcSizes) },
                set: { v in
                    UserDefaults.standard.set(v, forKey: Prefs.calcSizes)
                    model?.refreshAll()
                }))
            Divider()
            Toggle("Dual Browser", isOn: Binding(get: { dual }, set: { _ in model?.toggleDual() }))
                .keyboardShortcut("u")
            Toggle("Vertical Layout", isOn: Binding(
                get: { model?.verticalSplit ?? false },
                set: { model?.verticalSplit = $0 }))
                .disabled(!dual)
            Button("Swap Panes") { model?.swapPanes() }
                .keyboardShortcut("u", modifiers: [.command, .option])
                .disabled(!dual)
            Divider()
            Toggle("Right Shelf", isOn: Binding(
                get: { model?.showRightShelf ?? false },
                set: { model?.showRightShelf = $0 }))
                .keyboardShortcut("r", modifiers: [.command, .option])
            Toggle("Bottom Shelf", isOn: Binding(
                get: { model?.showBottomShelf ?? false },
                set: { model?.showBottomShelf = $0 }))
                .keyboardShortcut("b", modifiers: [.command, .option])
            Toggle("Bookmarks Bar", isOn: Binding(
                get: { model?.showBookmarksBar ?? false },
                set: { model?.showBookmarksBar = $0 }))
                .keyboardShortcut("b", modifiers: [.command, .shift])
            Toggle("Preview in Sidebar", isOn: Binding(
                get: { model?.sidebarModule == .preview },
                set: { _ in model?.togglePreviewInSidebar() }))
                .keyboardShortcut("p", modifiers: [.command, .option])
            Menu("Modules") {
                ForEach(ShelfModule.allCases) { m in
                    Button(m.title) { model?.showModule(m) }
                }
            }
            Button("Reset List Columns") { ListColumnsStore.reset() }
            Divider()
            Button("Reload") { model?.refreshAll() }
                .keyboardShortcut("r")
            Divider()
        }

        CommandMenu("Go") {
            Button("Back") { model?.activeTab.goBack() }
                .keyboardShortcut("[")
            Button("Forward") { model?.activeTab.goForward() }
                .keyboardShortcut("]")
            Button("Enclosing Folder") { model?.activeTab.goUp() }
                .keyboardShortcut(.upArrow)
            Button("Open Selection") { model?.openSelection() }
                .keyboardShortcut(.downArrow)
            Divider()
            goButton("Computer", "/", "c")
            goButton("Home", NSHomeDirectory(), "h")
            goButton("Desktop", NSHomeDirectory() + "/Desktop", "d")
            goButton("Documents", NSHomeDirectory() + "/Documents", "o")
            Button("Downloads") { model?.activeTab.navigate(to: URL(fileURLWithPath: NSHomeDirectory() + "/Downloads")) }
                .keyboardShortcut("l", modifiers: [.command, .option])
            goButton("Applications", "/Applications", "a")
            goButton("Utilities", "/Applications/Utilities", "u")
            goButton("Volumes", "/Volumes", "v")
            Divider()
            Menu("Recent Folders") {
                ForEach(PlacesStore.shared.recents.prefix(15), id: \.self) { u in
                    Button(u.tildePath) { model?.activeTab.navigate(to: u) }
                }
                Divider()
                Button("Clear Menu") { PlacesStore.shared.clearRecents() }
            }
            Button("Go to Folder…") { model?.sheet = .goToFolder }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            Divider()
            Button("Switch to Other Pane") { model?.switchPane() }
                .keyboardShortcut(.tab, modifiers: .option)
                .disabled(!dual)
            Button("Show Same Folder in Other Pane") { model?.matchOtherPane() }
                .keyboardShortcut("=", modifiers: [.command, .option])
                .disabled(!dual)
            Button("Select Next Tab") { model?.activePane.selectTab(offset: 1) }
                .keyboardShortcut(.tab, modifiers: .control)
            Button("Select Previous Tab") { model?.activePane.selectTab(offset: -1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
        }

        CommandMenu("Commands") {
            Button("Copy to Other Pane") { model?.copyToOtherPane() }
                .keyboardShortcut(functionKey(5), modifiers: [])
                .disabled(!dual || !hasSelection)
            Button("Move to Other Pane") { model?.moveToOtherPane() }
                .keyboardShortcut(functionKey(6), modifiers: [])
                .disabled(!dual || !hasSelection)
            Button("Add to Drop Stack") { model?.addToDropStack() }
                .keyboardShortcut("k", modifiers: [.command, .option])
                .disabled(!hasSelection)
            Divider()
            Button("Batch Rename…") { model?.openBatchRename() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Compare Folders…") { model?.openCompare() }
            Button("Synchronize Folders…") { model?.openCompare() }
            Button("Find Duplicates…") { model?.openFindDuplicates() }
            Button("Directory Listing…") { model?.openDirectoryListing() }
            Divider()
            Button("Open in Terminal") { model?.openInTerminal() }
                .keyboardShortcut("t", modifiers: [.command, .option])
            Button("Show Terminal Module") { model?.showModule(.shell) }
                .keyboardShortcut("t", modifiers: [.command, .control])
            Button("Reveal in Finder") { model?.revealInFinder() }
                .keyboardShortcut("r", modifiers: [.command, .control])
            Divider()
            Button("Add to Sidebar") { model?.addToSidebar() }
            Button("Add to Bookmarks Bar") { model?.addBookmark() }
        }
    }

    private func goButton(_ title: String, _ path: String, _ key: Character) -> some View {
        Button(title) { model?.activeTab.navigate(to: URL(fileURLWithPath: path)) }
            .keyboardShortcut(KeyEquivalent(key), modifiers: [.command, .shift])
    }
}
