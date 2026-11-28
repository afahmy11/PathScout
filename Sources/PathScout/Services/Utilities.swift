import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Formatting

enum Fmt {
    static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    static func size(_ bytes: Int64) -> String { byteFormatter.string(fromByteCount: bytes) }

    static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    /// Short numeric date as in Path Finder's list view, e.g. "19/11/2026, 3:21 PM".
    static let listDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        f.doesRelativeDateFormatting = false
        return f
    }()

    static func listDate(_ d: Date?) -> String {
        guard let d, d != .distantPast else { return "--" }
        return listDateFormatter.string(from: d)
    }

    static func date(_ d: Date?) -> String {
        guard let d, d != .distantPast else { return "--" }
        return dateFormatter.string(from: d)
    }
}

// MARK: - Path helpers

extension URL {
    /// Name shown in the UI. The root folder shows the startup volume name.
    var displayName: String {
        if path == "/" {
            return (try? resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? "Macintosh HD"
        }
        return FileManager.default.displayName(atPath: path)
    }

    /// Path with the home folder abbreviated to `~`.
    var tildePath: String { (path as NSString).abbreviatingWithTildeInPath }

    /// A canonical directory URL (trailing slash, no `..`).
    var asDirectory: URL { URL(fileURLWithPath: standardizedFileURL.path, isDirectory: true) }

    /// The real folder behind a symbolic link at the end of the path. Directory listing APIs
    /// don't follow a final symlink (they fail with "not a directory"), so list this instead.
    var listingURL: URL {
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil else { return self }
        return URL(fileURLWithPath: resolvingSymlinksInPath().path, isDirectory: true)
    }

    /// Converts `file:///.file/id=…` reference URLs into path URLs.
    var normalizedFileURL: URL { (self as NSURL).filePathURL ?? self }
}

/// Expands `~` and resolves relative paths against `base`.
func expandPath(_ raw: String, relativeTo base: URL) -> URL {
    var p = (raw.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
    if !p.hasPrefix("/") { p = base.appendingPathComponent(p).path }
    return URL(fileURLWithPath: p).standardizedFileURL
}

/// True when `url` is a directory (follows symlinks).
func dirExists(_ url: URL) -> Bool {
    var isDir: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
}

/// True when something exists at `url`, including broken symlinks.
func itemExists(_ url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
}

func isPackage(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
}

/// A folder the browser can navigate into (directory that is not a bundle).
func isBrowsableFolder(_ url: URL) -> Bool { dirExists(url) && !isPackage(url) }

// MARK: - Tags

enum TagColor: String, CaseIterable, Identifiable {
    case red = "Red", orange = "Orange", yellow = "Yellow", green = "Green", blue = "Blue", purple = "Purple", gray = "Gray"

    var id: String { rawValue }

    var nsColor: NSColor {
        switch self {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .gray: .systemGray
        }
    }

    var color: Color { Color(nsColor: nsColor) }

    static func color(forTag name: String) -> Color { TagColor(rawValue: name)?.color ?? .secondary }

    /// Non-template dot image so menus keep the colour.
    var menuImage: NSImage {
        let color = nsColor
        let img = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        img.isTemplate = false
        return img
    }
}

enum FileTags {
    static func get(_ url: URL) -> [String] {
        (try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
    }

    static func set(_ tags: [String], on url: URL) throws {
        try (url as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
    }
}

// MARK: - Icons

@MainActor
enum Icons {
    private static let cache = NSCache<NSString, NSImage>()

    static func icon(_ url: URL) -> NSImage {
        let key = url.path as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        cache.setObject(img, forKey: key)
        return img
    }

    /// A 16pt copy suitable for menus.
    static func small(_ url: URL, size: CGFloat = 16) -> NSImage {
        let img = (icon(url).copy() as? NSImage) ?? NSImage()
        img.size = NSSize(width: size, height: size)
        return img
    }

    static func invalidate(_ url: URL) { cache.removeObject(forKey: url.path as NSString) }

    /// Monochrome SF Symbol for a sidebar place.
    static func sidebarSymbol(for url: URL) -> String {
        let home = NSHomeDirectory()
        let path = url.standardizedFileURL.path
        switch path {
        case "/": return "internaldrive"
        case home: return "house"
        case home + "/Desktop": return "menubar.dock.rectangle"
        case home + "/Documents": return "doc"
        case home + "/Downloads": return "arrow.down.circle"
        case home + "/Pictures": return "photo"
        case home + "/Music": return "music.note"
        case home + "/Movies": return "film"
        case home + "/Library": return "building.columns"
        case "/Applications", home + "/Applications": return "square.grid.2x2"
        case "/Applications/Utilities": return "wrench.and.screwdriver"
        default: break
        }
        let real = url.resolvingSymlinksInPath().path
        if real.contains("/Library/Mobile Documents") { return "icloud" }
        if real.contains("/Library/CloudStorage/") { return "cloud" }
        if path.hasPrefix("/Volumes/") && url.deletingLastPathComponent().path == "/Volumes" {
            let local = (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) ?? true
            return local ? "externaldrive" : "server.rack"
        }
        return "folder"
    }
}

// MARK: - Menus built on demand

/// NSMenuItem that runs a closure; used for lazily built pop-up menus.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, image: NSImage? = nil, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        self.target = self
        self.image = image
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func fire() { handler() }
}

@MainActor
enum FolderMenu {
    /// Pops up a menu of the sub-folders of `url` at the mouse location.
    static func popUp(for url: URL, includeHidden: Bool, onPick: @escaping (URL) -> Void) {
        let menu = NSMenu()
        let subfolders = DirectoryLoader.subfolders(of: url, includeHidden: includeHidden)
        if subfolders.isEmpty {
            let item = NSMenuItem(title: "No Folders", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        for folder in subfolders.prefix(400) {
            menu.addItem(ClosureMenuItem(title: folder.lastPathComponent, image: Icons.small(folder)) { onPick(folder) })
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

// MARK: - Panels

@MainActor
enum Panels {
    static func chooseFolder(startingAt url: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = url
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseApplication() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        return panel.runModal() == .OK ? panel.url : nil
    }
}
