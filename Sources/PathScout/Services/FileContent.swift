import AppKit
import Observation
import PDFKit
import UniformTypeIdentifiers

/// Reading a file's contents: what kind it is, copying it to the clipboard, loading it as text.
enum FileContent {
    enum Kind {
        case text, image, pdf, other
    }

    static let maxTextSize = 10 * 1024 * 1024

    static func kind(of url: URL) -> Kind {
        guard !dirExists(url) else { return .other }
        if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
            if type.conforms(to: .pdf) { return .pdf }
            if type.conforms(to: .image) { return .image }
            if type.conforms(to: .rtf) || type.conforms(to: .rtfd) || type.conforms(to: .flatRTFD) { return .other }
            if type.conforms(to: .text) { return looksLikeText(url) ? .text : .other }
            let binaryFamilies: [UTType] = [.audiovisualContent, .archive, .application, .font, .diskImage, .executable, .spreadsheet, .presentation]
            if binaryFamilies.contains(where: { type.conforms(to: $0) }) { return .other }
        }
        // Unknown type (no extension, dotfiles, logs…): sniff the bytes.
        return looksLikeText(url) ? .text : .other
    }

    /// No NUL bytes in the first 8 KB (UTF-16 files with a BOM also count as text).
    static func looksLikeText(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 8192), !data.isEmpty else { return true }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return true }
        return !data.contains(0)
    }

    static func copyLabel(for kind: Kind) -> String {
        switch kind {
        case .text: "Copy Text"
        case .image: "Copy Image"
        case .pdf: "Copy PDF"
        case .other: "Copy File"
        }
    }

    static func loadText(_ url: URL) throws -> (text: String, encoding: String.Encoding) {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maxTextSize else {
            throw OpError("“\(url.lastPathComponent)” is too large to open as text (\(Fmt.size(Int64(size)))).")
        }
        var encoding = String.Encoding.utf8
        if let text = try? String(contentsOf: url, usedEncoding: &encoding) { return (text, encoding) }
        let data = try Data(contentsOf: url)
        if let text = String(data: data, encoding: .utf8) { return (text, .utf8) }
        if let text = String(data: data, encoding: .isoLatin1) { return (text, .isoLatin1) }
        throw OpError("“\(url.lastPathComponent)” can't be read as text.")
    }

    /// Puts the file's contents on the clipboard: text as text, images as images,
    /// PDFs as PDF data plus their text, anything else as the file itself.
    static func copyToPasteboard(_ url: URL, pasteboard: NSPasteboard = .general) throws {
        let pb = pasteboard
        switch kind(of: url) {
        case .text:
            let text = try loadText(url).text
            pb.clearContents()
            pb.setString(text, forType: .string)
        case .image:
            guard let image = NSImage(contentsOf: url) else { throw OpError("“\(url.lastPathComponent)” can't be read as an image.") }
            pb.clearContents()
            pb.writeObjects([image])
        case .pdf:
            let data = try Data(contentsOf: url)
            let text = PDFDocument(data: data)?.string
            pb.clearContents()
            pb.declareTypes(text == nil ? [.pdf] : [.pdf, .string], owner: nil)
            pb.setData(data, forType: .pdf)
            if let text { pb.setString(text, forType: .string) }
        case .other:
            pb.clearContents()
            pb.writeObjects([url as NSURL])
        }
    }
}

/// A text file open in the built-in editor.
@MainActor
@Observable
final class TextEditSession {
    let url: URL
    var text: String { didSet { isDirty = true } }
    private(set) var isDirty = false
    var errorText: String?
    /// Set when the file changed on disk since it was opened and a save needs confirming.
    var externalChange = false

    @ObservationIgnored private var encoding: String.Encoding
    @ObservationIgnored private var loadedDate: Date?

    init(url: URL) throws {
        let loaded = try FileContent.loadText(url)
        self.url = url
        text = loaded.text
        encoding = loaded.encoding
        loadedDate = Self.modificationDate(url)
    }

    @discardableResult
    func save(force: Bool = false) -> Bool {
        if !force, let opened = loadedDate, let now = Self.modificationDate(url), abs(now.timeIntervalSince(opened)) > 0.5 {
            externalChange = true
            return false
        }
        var data = text.data(using: encoding, allowLossyConversion: false)
        if data == nil {
            // The original encoding can't hold the new text (e.g. emoji in Latin-1): switch to UTF-8.
            encoding = .utf8
            data = text.data(using: .utf8)
        }
        do {
            // Written in place (not atomically) so permissions, tags and other metadata stay.
            try data?.write(to: url)
            isDirty = false
            externalChange = false
            errorText = nil
            loadedDate = Self.modificationDate(url)
            return true
        } catch {
            errorText = error.localizedDescription
            return false
        }
    }

    func revert() {
        do {
            let loaded = try FileContent.loadText(url)
            text = loaded.text
            encoding = loaded.encoding
            isDirty = false
            externalChange = false
            errorText = nil
            loadedDate = Self.modificationDate(url)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private static func modificationDate(_ url: URL) -> Date? {
        // FileManager, not URL resource values: those are cached per URL and would miss outside edits.
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}
