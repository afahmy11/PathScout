import Foundation

/// One entry in a folder listing. Snapshot of the file's metadata at load time.
struct FileItem: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String
    let isDirectory: Bool
    let isPackage: Bool
    let isHidden: Bool
    let isSymlink: Bool
    let isAlias: Bool
    let size: Int64
    let modified: Date
    let created: Date
    let kind: String
    let tags: [String]
    /// For Finder aliases: the resolved original (nil if it can't be found).
    let aliasTarget: URL?
    /// The alias points at a folder, so it can be expanded/opened like one.
    let aliasTargetIsFolder: Bool
    /// Nesting level in the list view's outline (0 = the tab's folder).
    var depth = 0

    var id: URL { url }

    /// A row that can be expanded in the list view: a folder, or an alias to a folder.
    var expandable: Bool { isBrowsable || aliasTargetIsFolder }

    /// The folder whose contents an expanded row shows.
    var browseURL: URL { aliasTargetIsFolder ? (aliasTarget ?? url) : url }

    /// A folder the browser navigates into (bundles such as .app open instead).
    var isBrowsable: Bool { isDirectory && !isPackage }

    /// Folders sort before every file when sorting by size.
    var sortSize: Int64 { isBrowsable ? -1 : size }

    static let resourceKeys: Set<URLResourceKey> = [
        .isDirectoryKey, .isPackageKey, .isHiddenKey, .isSymbolicLinkKey, .isAliasFileKey,
        .fileSizeKey, .contentModificationDateKey, .creationDateKey,
        .localizedTypeDescriptionKey, .tagNamesKey,
    ]

    init?(url raw: URL) {
        guard let v = try? raw.resourceValues(forKeys: Self.resourceKeys) else { return nil }
        let link = v.isSymbolicLink ?? false
        var directory = v.isDirectory ?? false
        if link { directory = dirExists(raw) }

        url = URL(fileURLWithPath: raw.path, isDirectory: directory)
        name = raw.lastPathComponent
        isDirectory = directory
        isPackage = v.isPackage ?? false
        isHidden = (v.isHidden ?? false) || raw.lastPathComponent.hasPrefix(".")
        isSymlink = link
        isAlias = (v.isAliasFile ?? false) && !link
        size = Int64(v.fileSize ?? 0)
        modified = v.contentModificationDate ?? .distantPast
        created = v.creationDate ?? .distantPast
        kind = v.localizedTypeDescription ?? (directory ? "Folder" : "Document")
        tags = v.tagNames ?? []
        if (v.isAliasFile ?? false) && !link, let target = try? URL(resolvingAliasFileAt: raw, options: [.withoutUI, .withoutMounting]) {
            aliasTarget = target
            aliasTargetIsFolder = isBrowsableFolder(target)
        } else {
            aliasTarget = nil
            aliasTargetIsFolder = false
        }
    }
}

enum ViewMode: String, CaseIterable, Identifiable {
    case list, icons, columns

    var id: String { rawValue }

    var title: String {
        switch self {
        case .list: "List"
        case .icons: "Icons"
        case .columns: "Columns"
        }
    }

    var symbol: String {
        switch self {
        case .list: "list.bullet"
        case .icons: "square.grid.2x2"
        case .columns: "rectangle.split.3x1"
        }
    }
}
