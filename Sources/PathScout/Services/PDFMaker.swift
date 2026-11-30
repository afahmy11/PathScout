import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Builds one PDF from several files, in order: each image becomes a page (A4, portrait or
/// landscape to match, scaled to fit), each text or RTF file flows over as many A4 pages as it
/// needs, and existing PDFs have their pages appended as they are.
enum PDFMaker {
    static let a4 = CGSize(width: 595.28, height: 841.89)
    static let textMargin: CGFloat = 54
    static let imageMargin: CGFloat = 36

    enum Source { case image, text, richText, pdf }

    static func source(of url: URL) -> Source? {
        guard !dirExists(url) else { return nil }
        if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType,
           type.conforms(to: .rtf) || type.conforms(to: .rtfd) || type.conforms(to: .flatRTFD) {
            return .richText
        }
        switch FileContent.kind(of: url) {
        case .image: return .image
        case .text: return .text
        case .pdf: return .pdf
        case .other: return nil
        }
    }

    /// Offered in the context menu: every selected item can go into a PDF, and it isn't just one PDF.
    static func canCreate(from urls: [URL]) -> Bool {
        guard !urls.isEmpty, urls.count <= 500 else { return false }
        let sources = urls.map(source(of:))
        guard !sources.contains(where: { $0 == nil }) else { return false }
        return !(urls.count == 1 && sources[0] == .pdf)
    }

    /// Writes the PDF next to the first file and returns its location.
    static func create(from urls: [URL]) throws -> URL {
        guard let first = urls.first else { throw OpError("Nothing to put in a PDF.") }
        let name = urls.count == 1 ? first.deletingPathExtension().lastPathComponent : "Combined"
        let dest = FileOps.uniqueURL(first.deletingLastPathComponent().appendingPathComponent(name + ".pdf"))
        try write(urls, to: dest, title: name)
        return dest
    }

    static func write(_ urls: [URL], to dest: URL, title: String) throws {
        let info: [CFString: Any] = [kCGPDFContextTitle: title, kCGPDFContextCreator: "PathScout"]
        guard let ctx = CGContext(dest as CFURL, mediaBox: nil, info as CFDictionary) else {
            throw OpError("Couldn't create “\(dest.lastPathComponent)”.")
        }
        var pages = 0
        do {
            for url in urls {
                guard let kind = source(of: url) else {
                    throw OpError("“\(url.lastPathComponent)” isn't an image or text file.")
                }
                switch kind {
                case .image: pages += try addImage(url, to: ctx)
                case .text: pages += try addText(textString(url), to: ctx)
                case .richText: pages += try addText(richText(url), to: ctx)
                case .pdf: pages += try addPDF(url, to: ctx)
                }
            }
        } catch {
            ctx.closePDF()
            try? FileManager.default.removeItem(at: dest)
            throw error
        }
        ctx.closePDF()
        if pages == 0 {
            try? FileManager.default.removeItem(at: dest)
            throw OpError("The selected files have no pages to put in a PDF.")
        }
    }

    // MARK: Images

    private static func addImage(_ url: URL, to ctx: CGContext) throws -> Int {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { throw OpError("“\(url.lastPathComponent)” can't be read as an image.") }
        // A "thumbnail" at full size applies the EXIF orientation (photos taken sideways).
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(w, h),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
            throw OpError("“\(url.lastPathComponent)” can't be read as an image.")
        }
        let size = CGSize(width: image.width, height: image.height)
        let page = size.width > size.height ? CGSize(width: a4.height, height: a4.width) : a4
        var media = CGRect(origin: .zero, size: page)
        let avail = media.insetBy(dx: imageMargin, dy: imageMargin)
        // Scale down to fit; small images keep their size (1 px = 1 pt) instead of being blown up.
        let scale = min(1, avail.width / size.width, avail.height / size.height)
        let drawn = CGSize(width: size.width * scale, height: size.height * scale)
        let rect = CGRect(x: (page.width - drawn.width) / 2, y: (page.height - drawn.height) / 2,
                          width: drawn.width, height: drawn.height)
        ctx.beginPage(mediaBox: &media)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: rect)
        ctx.endPage()
        return 1
    }

    // MARK: Text

    private static func textString(_ url: URL) throws -> NSAttributedString {
        let text = try FileContent.loadText(url).text
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.black,
            .paragraphStyle: paragraph,
        ])
    }

    private static func richText(_ url: URL) throws -> NSAttributedString {
        guard let text = try? NSMutableAttributedString(url: url, options: [:], documentAttributes: nil) else {
            throw OpError("“\(url.lastPathComponent)” can't be read as rich text.")
        }
        // Text without a colour of its own prints black (not the dark-mode label colour).
        text.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if value == nil { text.addAttribute(.foregroundColor, value: NSColor.black, range: range) }
        }
        return text
    }

    /// Lays the text out over A4 pages and draws them.
    private static func addText(_ text: NSAttributedString, to ctx: CGContext) throws -> Int {
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let box = CGSize(width: a4.width - 2 * textMargin, height: a4.height - 2 * textMargin)
        // Add pages until the last one ends at the end of the text.
        var containers: [NSTextContainer] = []
        var laidOut = 0
        repeat {
            let container = NSTextContainer(size: box)
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            containers.append(container)
            let range = layout.glyphRange(for: container)
            if range.length == 0 && laidOut > 0 { break }   // nothing more fits (shouldn't happen)
            laidOut = NSMaxRange(range)
        } while laidOut < layout.numberOfGlyphs && containers.count < 20_000

        for container in containers {
            var media = CGRect(origin: .zero, size: a4)
            ctx.beginPage(mediaBox: &media)
            ctx.saveGState()
            // AppKit text draws top-down: flip the page.
            ctx.translateBy(x: 0, y: a4.height)
            ctx.scaleBy(x: 1, y: -1)
            let previous = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            let glyphs = layout.glyphRange(for: container)
            let origin = CGPoint(x: textMargin, y: textMargin)
            layout.drawBackground(forGlyphRange: glyphs, at: origin)
            layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
            NSGraphicsContext.current = previous
            ctx.restoreGState()
            ctx.endPage()
        }
        return containers.count
    }

    // MARK: PDFs

    private static func addPDF(_ url: URL, to ctx: CGContext) throws -> Int {
        guard let doc = CGPDFDocument(url as CFURL) else { throw OpError("“\(url.lastPathComponent)” can't be read as a PDF.") }
        guard doc.isUnlocked else { throw OpError("“\(url.lastPathComponent)” is password protected.") }
        guard doc.numberOfPages > 0 else { return 0 }
        for i in 1...doc.numberOfPages {
            guard let page = doc.page(at: i) else { continue }
            let crop = page.getBoxRect(.cropBox)
            let turned = page.rotationAngle % 180 != 0
            var media = CGRect(x: 0, y: 0, width: turned ? crop.height : crop.width, height: turned ? crop.width : crop.height)
            ctx.beginPage(mediaBox: &media)
            ctx.concatenate(page.getDrawingTransform(.cropBox, rect: media, rotate: 0, preserveAspectRatio: true))
            ctx.drawPDFPage(page)
            ctx.endPage()
        }
        return doc.numberOfPages
    }
}
