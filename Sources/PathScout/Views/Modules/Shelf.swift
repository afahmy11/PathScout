import AppKit
import SwiftUI

enum ShelfPlacement {
    case right, bottom, sidebar
}

/// One shelf slot: a module picker header plus the chosen module.
struct ShelfSlot: View {
    let model: WindowModel
    @Binding var module: ShelfModule
    let placement: ShelfPlacement

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(ShelfModule.allCases) { m in
                        Button { module = m } label: { Label(m.title, systemImage: m.symbol) }
                    }
                    Divider()
                    if placement == .sidebar {
                        Button("Move \(module.title) to Right Shelf") { model.moveSidebarModuleToShelf() }
                    } else {
                        Button("Move \(module.title) to Sidebar") { model.moveToSidebar(module) }
                    }
                } label: {
                    Label(module.title, systemImage: module.symbol)
                        .font(.system(size: 12, weight: .semibold))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Spacer()
                if placement == .sidebar {
                    Button { model.moveSidebarModuleToShelf() } label: { Image(systemName: "sidebar.right") }
                        .buttonStyle(.borderless)
                        .help("Move \(module.title) to the Right Shelf")
                } else {
                    Button { model.moveToSidebar(module) } label: { Image(systemName: "sidebar.left") }
                        .buttonStyle(.borderless)
                        .help("Move \(module.title) to the Sidebar")
                }
                if placement != .right {
                    Button {
                        if placement == .bottom { model.showBottomShelf = false } else { model.sidebarModule = nil }
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    }
                    .buttonStyle(.borderless)
                    .help(placement == .bottom ? "Hide Shelf" : "Remove from Sidebar")
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(.bar)
            Divider()
            ModuleView(model: model, module: module)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct ModuleView: View {
    let model: WindowModel
    let module: ShelfModule

    var body: some View {
        switch module {
        case .preview: PreviewModule(model: model)
        case .info: InfoModule(model: model)
        case .permissions: PermissionsModule(model: model)
        case .hex: HexModule(model: model)
        case .shell: ShellModule(model: model)
        case .sizeBrowser: SizeBrowserModule(model: model)
        case .dropStack: DropStackModule(model: model)
        }
    }
}
