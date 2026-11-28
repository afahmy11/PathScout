import AppKit
import UniformTypeIdentifiers

/// One macOS Service (an app service or an Automator Quick Action) that takes files.
struct SystemService: Identifiable, Hashable {
    /// Full menu title; "App/Action" titles are shown in a submenu named after the app.
    let title: String
    /// UTIs from NSSendFileTypes; the service takes items conforming to any of them.
    let fileTypes: [String]
    /// NSSendTypes includes a file-name/URL type, so any file or folder is accepted.
    let acceptsAnyFile: Bool

    var id: String { title }

    var group: String? {
        guard let slash = title.firstIndex(of: "/") else { return nil }
        return String(title[..<slash])
    }

    var shortTitle: String {
        guard let slash = title.firstIndex(of: "/") else { return title }
        return String(title[title.index(after: slash)...])
    }

    func accepts(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty else { return false }
        if acceptsAnyFile { return true }
        let types = fileTypes.compactMap { UTType($0) }
        guard !types.isEmpty else { return false }
        return urls.allSatisfy { url in
            let real = url.resolvingSymlinksInPath()
            let itemType = (try? real.resourceValues(forKeys: [.contentTypeKey]).contentType)
                ?? (dirExists(real) ? .folder : .data)
            return types.contains { itemType.conforms(to: $0) }
        }
    }
}

/// Reads the services macOS knows about from the system services cache and runs them with
/// `NSPerformService`, so file context menus can offer the same Services Finder shows.
@MainActor
enum SystemServices {
    private static var cached: (date: Date, services: [SystemService])?

    private static var cacheURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/com.apple.nsservicescache.plist")
    }

    private static let fileSendTypes: Set<String> = [
        "NSFilenamesPboardType", "public.file-url", "NSPasteboardTypeFileURL", "NSURLPboardType", "public.url",
    ]

    /// Every file-accepting service that is not switched off for context menus, sorted by title.
    static func all() -> [SystemService] {
        let modified = (try? FileManager.default.attributesOfItem(atPath: cacheURL.path))?[.modificationDate] as? Date ?? .distantPast
        if let cached, cached.date == modified { return cached.services }

        guard let data = try? Data(contentsOf: cacheURL),
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let bundles = root["ServicesCache"] as? [String: [String: Any]]
        else { return [] }

        let status = UserDefaults(suiteName: "pbs")?.dictionary(forKey: "NSServicesStatus") ?? [:]
        var seen = Set<String>()
        var services: [SystemService] = []
        for (_, bundle) in bundles {
            let bundleID = bundle["bundle_id"] as? String
            for entry in bundle["service_dicts"] as? [[String: Any]] ?? [] {
                guard let title = (entry["NSMenuItem"] as? [String: Any])?["default"] as? String, !title.isEmpty else { continue }
                let fileTypes = entry["NSSendFileTypes"] as? [String] ?? []
                let sendTypes = entry["NSSendTypes"] as? [String] ?? []
                let anyFile = sendTypes.contains(where: fileSendTypes.contains)
                guard !fileTypes.isEmpty || anyFile else { continue }

                // Switched off in System Settings › Keyboard › Keyboard Shortcuts › Services?
                let message = entry["NSMessage"] as? String ?? ""
                let key = "\(bundleID ?? "(null)") - \(title) - \(message)"
                if let modes = (status[key] as? [String: Any])?["presentation_modes"] as? [String: Any],
                   let contextMenu = modes["ContextMenu"] as? Bool, !contextMenu { continue }

                guard seen.insert(title).inserted else { continue }
                services.append(SystemService(title: title, fileTypes: fileTypes, acceptsAnyFile: anyFile))
            }
        }
        services.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        cached = (modified, services)
        return services
    }

    static func services(for urls: [URL]) -> [SystemService] {
        all().filter { $0.accepts(urls) }
    }

    /// Puts the items on a private pasteboard (as file URLs and file names) and runs the service.
    @discardableResult
    static func perform(_ service: SystemService, on urls: [URL]) -> Bool {
        let pb = NSPasteboard.withUniqueName()
        pb.clearContents()
        pb.writeObjects(urls.map { $0.resolvingSymlinksInPath() as NSURL })
        let filenames = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        pb.addTypes([filenames], owner: nil)
        pb.setPropertyList(urls.map { $0.resolvingSymlinksInPath().path }, forType: filenames)
        let ok = NSPerformService(service.title, pb)
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { pb.releaseGlobally() }
        return ok
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
