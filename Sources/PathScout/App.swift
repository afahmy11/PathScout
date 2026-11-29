import AppKit
import SwiftUI

@main
struct PathScoutApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        Prefs.register()
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    var body: some Scene {
        WindowGroup("PathScout", id: "browser") {
            MainWindowView()
        }
        .defaultSize(width: 1360, height: 840)
        .commands {
            SidebarCommands()
            AppCommands()
        }

        Settings {
            SettingsView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate()
        Debug.handleLaunchArguments()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// Launch flags used to verify the UI from the command line:
/// `--snapshot <file.png> [--delay s]` writes PNGs of the app's windows and quits,
/// `--dump-menu` prints the main menu and quits.
@MainActor
enum Debug {
    static func handleLaunchArguments() {
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        if args.contains("--selftest") {
            Task { await SelfTest.runIfRequested() }
            return
        }
        let delay = Double(value("--delay") ?? "") ?? 4
        if let path = value("--snapshot") {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated {
                    snapshot(to: path)
                    fflush(stdout)
                    exit(0)   // terminate(_:) is refused while a sheet is open
                }
            }
        }
        if args.contains("--select-preview-text") {
            // Selects the first word(s) of the read-only text preview, to check selection → Copy Selection.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                MainActor.assumeIsolated {
                    func find(_ v: NSView) -> NSTextView? {
                        if let tv = v as? NSTextView, !tv.isEditable, tv.isSelectable, tv.string.count > 5 { return tv }
                        for sub in v.subviews { if let f = find(sub) { return f } }
                        return nil
                    }
                    guard let root = NSApp.windows.first(where: \.isVisible)?.contentView, let tv = find(root) else {
                        print("select-preview-text: no read-only text view found"); return
                    }
                    tv.window?.makeFirstResponder(tv)
                    tv.setSelectedRange(NSRange(location: 0, length: min(6, tv.string.count)))
                    print("select-preview-text: selectable=\(tv.isSelectable) editable=\(tv.isEditable) selected=\"\((tv.string as NSString).substring(with: tv.selectedRange()))\"")
                }
            }
        }
        if let name = value("--perform-service"), let i = args.firstIndex(of: "--perform-service"), i + 2 < args.count {
            // Runs one service on a file: --perform-service "<menu title>" <path>
            let target = URL(fileURLWithPath: args[i + 2])
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated {
                    guard let service = SystemServices.services(for: [target]).first(where: { $0.title == name }) else {
                        print("perform-service: “\(name)” is not offered for \(target.lastPathComponent)"); exit(2)
                    }
                    print("perform-service: \(SystemServices.perform(service, on: [target]) ? "ran" : "FAILED") “\(name)”")
                    fflush(stdout)
                    // Stay alive while the service reads the pasteboard and runs.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { exit(0) }
                }
            }
            return
        }
        if args.contains("--dump-rows") {
            // Prints the row metrics of every table/outline in the window (list views, sidebar).
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated {
                    func walk(_ v: NSView) {
                        if let t = v as? NSTableView, t.numberOfRows > 0 {
                            let r = t.rect(ofRow: 0)
                            print("rows: \(type(of: t)) rows=\(t.numberOfRows) rowHeight=\(t.rowHeight) firstRow=\(r.height) style=\(t.rowSizeStyle.rawValue) spacing=\(t.intercellSpacing.height) width=\(Int(t.bounds.width))")
                        }
                        v.subviews.forEach(walk)
                    }
                    NSApp.windows.filter(\.isVisible).compactMap(\.contentView).forEach(walk)
                    fflush(stdout)
                    exit(0)
                }
            }
        }
        if args.contains("--dump-menu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated {
                    if let menu = NSApp.mainMenu { dump(menu, depth: 0) }
                    NSApp.terminate(nil)
                }
            }
        }
    }

    private static func dump(_ menu: NSMenu, depth: Int) {
        for item in menu.items {
            if item.isSeparatorItem { continue }
            var key = ""
            if !item.keyEquivalent.isEmpty {
                let m = item.keyEquivalentModifierMask
                key = (m.contains(.control) ? "⌃" : "") + (m.contains(.option) ? "⌥" : "")
                    + (m.contains(.shift) ? "⇧" : "") + (m.contains(.command) ? "⌘" : "")
                key += item.keyEquivalent.unicodeScalars.map { s in
                    switch s.value {
                    case 0xF700: "↑"
                    case 0xF701: "↓"
                    case 0x08, 0x7F: "⌫"
                    case 0x09: "⇥"
                    case 0xF704...0xF70F: "F\(s.value - 0xF703)"
                    default: String(s)
                    }
                }.joined()
            }
            print(String(repeating: "  ", count: depth) + item.title + (key.isEmpty ? "" : "  [\(key)]"))
            if let sub = item.submenu, depth < 2 { dump(sub, depth: depth + 1) }
        }
    }

    private static func snapshot(to path: String) {
        let windows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil && $0.frame.width > 100 }
        if windows.isEmpty {
            print("snapshot: no visible windows (\(NSApp.windows.map { "\($0.className) visible=\($0.isVisible)" }))")
        }
        for (i, w) in windows.enumerated() {
            guard let view = w.contentView?.superview ?? w.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            let suffix = i == 0 ? "" : "-\(i)"
            let out = path.hasSuffix(".png") ? String(path.dropLast(4)) + suffix + ".png" : path + suffix
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
            print("snapshot: \(out) (\(w.title))")
        }
    }
}
