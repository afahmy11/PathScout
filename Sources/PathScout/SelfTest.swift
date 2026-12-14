import AppKit
import PDFKit

/// `PathScout --selftest <empty scratch folder>` runs the file-operation engine against real files,
/// prints PASS/FAIL per check and exits with the number of failures.
enum SelfTest {
    static func runIfRequested() async {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--selftest"), i + 1 < args.count else { return }
        let root = URL(fileURLWithPath: args[i + 1], isDirectory: true)
        let failures = await run(in: root)
        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
        fflush(stdout)
        exit(Int32(failures))
    }

    private static var failures = 0

    private static func check(_ name: String, _ condition: @autoclosure () throws -> Bool) {
        do {
            let ok = try condition()
            print((ok ? "PASS " : "FAIL ") + name)
            if !ok { failures += 1 }
        } catch {
            print("FAIL \(name): \(error.localizedDescription)")
            failures += 1
        }
    }

    private static func write(_ text: String, _ url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    static func run(in root: URL) async -> Int {
        let fm = FileManager.default
        try? fm.removeItem(at: root)
        try! fm.createDirectory(at: root, withIntermediateDirectories: true)
        let a = root.appendingPathComponent("A", isDirectory: true)
        let b = root.appendingPathComponent("B", isDirectory: true)
        try! fm.createDirectory(at: a, withIntermediateDirectories: true)
        try! fm.createDirectory(at: b, withIntermediateDirectories: true)
        try! write("one", a.appendingPathComponent("one.txt"))
        try! write("two", a.appendingPathComponent("two.txt"))

        // Listing
        let items = (try? DirectoryLoader.load(a)) ?? []
        check("load lists 2 files", items.count == 2)
        check("file item metadata", items.first { $0.name == "one.txt" }?.size == 3)

        // Listing a folder reached through a symbolic link (e.g. ~/OneDrive -> ~/Library/CloudStorage/…)
        let linkDir = root.appendingPathComponent("A link", isDirectory: true)
        try? fm.createSymbolicLink(at: URL(fileURLWithPath: linkDir.path), withDestinationURL: a)
        let viaLink = (try? DirectoryLoader.load(linkDir)) ?? []
        check("load lists a folder through a symlink", viaLink.count == 2)
        check("symlinked listing keeps the link path", viaLink.allSatisfy { $0.url.path.hasPrefix(linkDir.path + "/") })
        check("subfolders through a symlink", DirectoryLoader.subfolders(of: root, includeHidden: false).count >= 1)

        // New folder / file with unique names
        let f1 = try? FileOps.newFolder(named: "untitled folder", in: a)
        let f2 = try? FileOps.newFolder(named: "untitled folder", in: a)
        check("new folder", f1?.lastPathComponent == "untitled folder")
        check("new folder gets unique name", f2?.lastPathComponent == "untitled folder 2")
        let nf = try? FileOps.newFile(named: "notes.md", in: a)
        check("new file", nf.map { fm.fileExists(atPath: $0.path) } ?? false)
        check("rejects names with /", (try? FileOps.newFile(named: "a/b", in: a)) == nil)

        // Copy, duplicate, move
        let copied = try? FileOps.copy([a.appendingPathComponent("one.txt")], to: b)
        check("copy to other folder", copied?.first.flatMap(read) == "one")
        let again = try? FileOps.copy([a.appendingPathComponent("one.txt")], to: b)
        check("copy conflict keeps both", again?.first?.lastPathComponent == "one 2.txt")
        let dup = try? FileOps.duplicate([a.appendingPathComponent("two.txt")])
        check("duplicate", dup?.first?.lastPathComponent == "two copy.txt")
        let moved = try? FileOps.move([a.appendingPathComponent("two copy.txt")], to: b)
        check("move", moved?.first.map { fm.fileExists(atPath: $0.path) } == true
            && !fm.fileExists(atPath: a.appendingPathComponent("two copy.txt").path))
        check("refuses to copy folder into itself", (try? FileOps.copy([a], to: a.appendingPathComponent("untitled folder"))) == nil)

        // Rename and batch rename (including a swap)
        let renamed = try? FileOps.rename(a.appendingPathComponent("notes.md"), to: "Notes.md")
        check("case-only rename", renamed?.lastPathComponent == "Notes.md")
        check("rename refuses existing name", (try? FileOps.rename(a.appendingPathComponent("Notes.md"), to: "one.txt")) == nil)
        let swap = try? FileOps.batchRename([(a.appendingPathComponent("one.txt"), "two.txt"), (a.appendingPathComponent("two.txt"), "one.txt")])
        check("batch rename swaps names", swap?.count == 2
            && read(a.appendingPathComponent("one.txt")) == "two" && read(a.appendingPathComponent("two.txt")) == "one")

        // Alias and symlink
        let alias = try? FileOps.makeAlias([a.appendingPathComponent("one.txt")])
        check("make alias resolves", alias?.first.flatMap { try? URL(resolvingAliasFileAt: $0) }?.lastPathComponent == "one.txt")
        let link = try? FileOps.makeSymlink([a.appendingPathComponent("two.txt")])
        check("make symlink", link?.first.flatMap { try? fm.destinationOfSymbolicLink(atPath: $0.path) } == a.appendingPathComponent("two.txt").path)

        // Compress / decompress round trip
        let zip = try? FileOps.compress([a.appendingPathComponent("one.txt")])
        check("compress single item", zip?.lastPathComponent == "one.txt.zip")
        let multi = try? FileOps.compress([a.appendingPathComponent("one.txt"), a.appendingPathComponent("two.txt")])
        check("compress several items", multi?.lastPathComponent == "Archive.zip")
        if let multi {
            let out = try? FileOps.decompress(multi)
            check("decompress multi-item archive into folder", out?.lastPathComponent == "Archive"
                && read(out!.appendingPathComponent("two.txt")) == "one")
        }
        if let zip {
            let out = try? FileOps.decompress(zip)
            check("decompress single item next to archive", out?.lastPathComponent == "one 2.txt" && read(out!) == "two")
        }

        // Permissions and tags
        let target = a.appendingPathComponent("two.txt")
        try? FileOps.setPermissions([target], mode: 0o600, locked: false)
        let mode = ((try? fm.attributesOfItem(atPath: target.path))?[.posixPermissions] as? NSNumber)?.intValue
        check("set permissions", mode.map { $0 & 0o777 } == 0o600)
        try? FileTags.set(["Red", "Blue"], on: target)
        check("set tags", Set(FileTags.get(target)) == ["Red", "Blue"])

        // Folder sizes
        let size = await FileSizer.size(of: a)
        check("folder size counts files", size > 0)

        // Compare + sync
        let l = root.appendingPathComponent("L", isDirectory: true)
        let r = root.appendingPathComponent("R", isDirectory: true)
        try! fm.createDirectory(at: l.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try! fm.createDirectory(at: r, withIntermediateDirectories: true)
        try! write("same", l.appendingPathComponent("same.txt"))
        try! fm.copyItem(at: l.appendingPathComponent("same.txt"), to: r.appendingPathComponent("same.txt"))
        try! write("left only", l.appendingPathComponent("sub/only.txt"))
        try! write("old", r.appendingPathComponent("changed.txt"))
        try! fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: r.appendingPathComponent("changed.txt").path)
        try! write("new!", l.appendingPathComponent("changed.txt"))
        try! write("right", r.appendingPathComponent("right.txt"))
        let cmp = await FolderCompare.compare(left: l, right: r, recursive: true, byContent: true)
        let status = Dictionary(uniqueKeysWithValues: cmp.map { ($0.relPath, $0.status) })
        check("compare: identical", status["same.txt"] == .same)
        check("compare: left newer", status["changed.txt"] == .leftNewer)
        check("compare: only right", status["right.txt"] == .onlyRight)
        check("compare: left-only folder collapses children", status["sub"] == .onlyLeft && status["sub/only.txt"] == nil)
        _ = try? FileOps.sync(relPaths: ["changed.txt", "sub"], from: l, to: r)
        let after = await FolderCompare.compare(left: l, right: r, recursive: true, byContent: true)
        check("sync left → right", after.filter { $0.status != .same }.map(\.relPath) == ["right.txt"])

        // Duplicates
        let d = root.appendingPathComponent("D", isDirectory: true)
        try! fm.createDirectory(at: d.appendingPathComponent("deep"), withIntermediateDirectories: true)
        let blob = String(repeating: "x", count: 5000)
        try! write(blob, d.appendingPathComponent("a.txt"))
        try! write(blob, d.appendingPathComponent("deep/b.txt"))
        try! write(String(repeating: "y", count: 5000), d.appendingPathComponent("c.txt"))
        let dupes = await DuplicateFinder.find(in: d, includeHidden: false, minSize: 1)
        check("duplicates: one group of two", dupes.groups.count == 1 && dupes.groups.first?.files.count == 2)

        // File contents: kind detection, text loading, editing
        let c = root.appendingPathComponent("C", isDirectory: true)
        try! fm.createDirectory(at: c, withIntermediateDirectories: true)
        let txt = c.appendingPathComponent("notes.txt")
        let swiftFile = c.appendingPathComponent("main.swift")
        let noExt = c.appendingPathComponent("Makefile")
        let bin = c.appendingPathComponent("blob.dat")
        try! write("héllo\nworld", txt)
        try! write("print(1)", swiftFile)
        try! write("all:\n\techo hi", noExt)
        try! Data([0x00, 0x01, 0x02, 0xFF]).write(to: bin)
        _ = try? Shell.run("/usr/bin/sips", ["-s", "format", "png", "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericFolderIcon.icns", "--out", c.appendingPathComponent("icon.png").path])
        check("kind: .txt is text", FileContent.kind(of: txt) == .text)
        check("kind: source code is text", FileContent.kind(of: swiftFile) == .text)
        check("kind: extensionless text is text", FileContent.kind(of: noExt) == .text)
        check("kind: binary is not text", FileContent.kind(of: bin) == .other)
        check("kind: png is image", FileContent.kind(of: c.appendingPathComponent("icon.png")) == .image)
        check("kind: folder is other", FileContent.kind(of: c) == .other)
        check("load text keeps unicode", (try? FileContent.loadText(txt).text) == "héllo\nworld")

        let pb = NSPasteboard(name: NSPasteboard.Name("PathScout.selftest"))
        try? FileContent.copyToPasteboard(txt, pasteboard: pb)
        check("copy text contents", pb.string(forType: .string) == "héllo\nworld")
        try? FileContent.copyToPasteboard(c.appendingPathComponent("icon.png"), pasteboard: pb)
        check("copy image contents", pb.canReadObject(forClasses: [NSImage.self], options: nil))
        try? FileContent.copyToPasteboard(bin, pasteboard: pb)
        check("copy other file as file", (pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL])?.first?.lastPathComponent == "blob.dat")
        pb.releaseGlobally()

        try? FileTags.set(["Green"], on: txt)
        if let session = try? await MainActor.run(body: { try TextEditSession(url: txt) }) {
            await MainActor.run {
                check("editor not dirty when opened", !session.isDirty)
                session.text += "\nmore"
                check("editor dirty after typing", session.isDirty)
                check("editor saves", session.save() && !session.isDirty)
            }
            check("saved text on disk", read(txt) == "héllo\nworld\nmore")
            check("save keeps tags", FileTags.get(txt) == ["Green"])
            try? await Task.sleep(for: .seconds(1.1))
            try? write("changed elsewhere", txt)
            await MainActor.run {
                session.text = "mine"
                check("save refuses after outside change", !session.save() && session.externalChange)
                session.revert()
                check("revert reloads from disk", session.text == "changed elsewhere" && !session.isDirty)
            }
        } else {
            check("editor opens text file", false)
        }

        // List outline: expanding folders and Finder aliases to folders
        let o = root.appendingPathComponent("Outline", isDirectory: true)
        let elsewhere = root.appendingPathComponent("Elsewhere/Systems", isDirectory: true)
        try! fm.createDirectory(at: o.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try! fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try! write("x", o.appendingPathComponent("sub/inner.txt"))
        try! write("x", o.appendingPathComponent("zz file.txt"))
        try! write("1", elsewhere.appendingPathComponent("t1.txt"))
        try! write("2", elsewhere.appendingPathComponent("t2.txt"))
        let made = try? FileOps.makeAlias([elsewhere])
        if let alias = made?.first { try? fm.moveItem(at: alias, to: o.appendingPathComponent("Systems")) }
        let tab = await MainActor.run { BrowserTab(url: o, viewMode: .list, showHidden: false) }
        try? await Task.sleep(for: .milliseconds(600))
        await MainActor.run {
            let names = tab.listRows.map(\.name)
            check("outline: folders and folder aliases sort first", names == ["sub", "Systems", "zz file.txt"])
            check("outline: folder alias is expandable", tab.listRows.first { $0.name == "Systems" }?.expandable == true)
            check("outline: file is not expandable", tab.listRows.first { $0.name == "zz file.txt" }?.expandable == false)
            for row in tab.listRows where row.expandable { tab.expand(row) }
        }
        try? await Task.sleep(for: .milliseconds(600))
        await MainActor.run {
            let rows = tab.listRows.map { "\($0.depth):\($0.name)" }
            check("outline: expanded rows show children indented", rows == ["0:sub", "1:inner.txt", "0:Systems", "1:t1.txt", "1:t2.txt", "0:zz file.txt"])
            if let sub = tab.listRows.first(where: { $0.name == "sub" }) { tab.collapse(sub) }
            check("outline: collapse hides children", !tab.listRows.contains { $0.name == "inner.txt" } && tab.listRows.count == 5)
        }

        // Tab reordering
        await MainActor.run {
            let m = WindowModel()
            m.dualPane = true
            let left = m.panes[0], right = m.panes[1]
            left.tabs = [BrowserTab(url: a), BrowserTab(url: b), BrowserTab(url: c)]
            right.tabs = [BrowserTab(url: d)]
            right.selectedTabID = right.tabs[0].id
            let (ta, tb, tc) = (left.tabs[0], left.tabs[1], left.tabs[2])
            left.selectedTabID = ta.id
            m.moveTab(tc.id, to: left, at: ta.id)
            check("tabs: drag last tab onto first", left.tabs.map(\.id) == [tc.id, ta.id, tb.id])
            m.moveTab(tc.id, to: left, at: tb.id)
            check("tabs: drag first tab onto last", left.tabs.map(\.id) == [ta.id, tb.id, tc.id])
            m.moveTab(ta.id, to: left, at: nil)
            check("tabs: drop on empty strip moves to end", left.tabs.map(\.id) == [tb.id, tc.id, ta.id])
            m.moveTab(tb.id, to: right, at: nil)
            check("tabs: move to other pane", left.tabs.count == 2 && right.tabs.last?.id == tb.id && right.selectedTabID == tb.id)
            m.moveTab(right.tabs[0].id, to: left, at: nil)
            m.moveTab(right.tabs[0].id, to: left, at: nil)
            check("tabs: a pane keeps its last tab", right.tabs.count == 1)
        }

        // macOS Services
        await MainActor.run {
            let all = SystemServices.all()
            let forFolder = SystemServices.services(for: [a]).map(\.title)
            let forText = SystemServices.services(for: [a.appendingPathComponent("one.txt")]).map(\.title)
            print("     services: \(all.count) file services; folder → \(forFolder.prefix(12).joined(separator: ", "))")
            check("services: system cache is read", !all.isEmpty)
            check("services: Terminal offered for folders", forFolder.contains("New Terminal at Folder"))
            check("services: folder-only service not offered for a text file", !forText.contains("New Terminal at Folder"))
        }

        // Session encoding and sort keys
        let sampleTab = SessionState.Tab(path: "/tmp", view: "icons", iconSize: 96, sortKey: "size", ascending: false, showHidden: true)
        let sample = SessionState(
            panes: [.init(tabs: [sampleTab, sampleTab], selected: 1), .init(tabs: [sampleTab], selected: 0)],
            dualPane: true, verticalSplit: true, splitFraction: 0.3, activePane: 1, showSidebar: false,
            showRightShelf: false, showBottomShelf: true, showBookmarksBar: false, bottomShelfHeight: 150,
            rightShelfWidth: 400, sidebarModuleHeight: 250, rightTop: "hex", rightBottom: "info", bottom: "shell", sidebar: "preview")
        let decoded = (try? JSONEncoder().encode(sample)).flatMap { try? JSONDecoder().decode(SessionState.self, from: $0) }
        check("session round-trips through JSON", decoded?.panes.first?.tabs.count == 2 && decoded?.sidebar == "preview" && decoded?.splitFraction == 0.3)
        await MainActor.run {
            let panes = sample.makePanes()
            check("session rebuilds panes and tabs", panes?.count == 2 && panes?[0].tabs.count == 2 && panes?[0].activeTab.viewMode == .icons)
            let cmp = SortKeys.comparator("size", ascending: false)
            check("sort key round-trips", SortKeys.key(of: cmp) == "size" && cmp.order == .reverse)
        }
        check("missing folder falls back to nearest parent", existingFolder(root.path + "/gone/deeper").path == root.path)

        // Rename selects the name without its extension
        func sel(_ n: String, folder: Bool = false) -> String { (n as NSString).substring(with: renameSelection(for: n, isFolder: folder)) }
        check("rename: selects base name", sel("report.final.pdf") == "report.final")
        check("rename: no extension selects all", sel("README") == "README" && sel(".zshrc") == ".zshrc")
        check("rename: folders select the whole name", sel("Photos 2024.backup", folder: true) == "Photos 2024.backup")

        // SwiftUI's temporary copies of dragged / cut files map back to the originals
        do {
            let original = root.appendingPathComponent("moved-by-drag.txt")
            InternalDrag.note([original])
            let copy = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Caches/com.apple.SwiftUI.Drag-TEST/moved-by-drag.txt")
            let other = URL(fileURLWithPath: "/tmp/moved-by-drag.txt")
            check("drag copy maps to original", InternalDrag.originals([copy]) == [original])
            check("real paths are left alone", InternalDrag.originals([other]) == [other])
        }

        // Create PDF from files
        do {
            let pdfDir = root.appendingPathComponent("PDF", isDirectory: true)
            try? fm.createDirectory(at: pdfDir, withIntermediateDirectories: true)
            let wide = pdfDir.appendingPathComponent("wide.png")
            let image = NSImage(size: NSSize(width: 400, height: 200), flipped: false) { r in
                NSColor.systemBlue.setFill(); r.fill(); return true
            }
            if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                try? rep.representation(using: .png, properties: [:])?.write(to: wide)
            }
            let short = pdfDir.appendingPathComponent("short.txt")
            try? write("First page marker\nHello PDF", short)
            let long = pdfDir.appendingPathComponent("long.txt")
            try? write((1...400).map { "Line \($0) of a long text file" }.joined(separator: "\n") + "\nEND MARKER", long)
            let binary = pdfDir.appendingPathComponent("blob.bin")
            try? Data([0, 1, 2, 0, 255]).write(to: binary)

            check("pdf: offered for images and text", PDFMaker.canCreate(from: [wide, short, long]))
            check("pdf: not offered with a non-text file", !PDFMaker.canCreate(from: [short, binary]))
            check("pdf: not offered for a folder", !PDFMaker.canCreate(from: [pdfDir]))
            let made = try? PDFMaker.create(from: [wide, short, long])
            let doc = made.flatMap { PDFDocument(url: $0) }
            check("pdf: named Combined.pdf next to the files", made?.lastPathComponent == "Combined.pdf" && made?.deletingLastPathComponent().path == pdfDir.path)
            // 1 image page + 1 short text page + several pages for 400 lines.
            check("pdf: one page per image, text flows over pages", (doc?.pageCount ?? 0) >= 4)
            check("pdf: wide image gets a landscape page", (doc?.page(at: 0)?.bounds(for: .mediaBox).width ?? 0) > (doc?.page(at: 0)?.bounds(for: .mediaBox).height ?? 0))
            check("pdf: pages in selection order", doc?.page(at: 1)?.string?.contains("First page marker") == true
                && doc?.page(at: (doc?.pageCount ?? 1) - 1)?.string?.contains("END MARKER") == true)
            let single = try? PDFMaker.create(from: [short])
            check("pdf: single file named after it", single?.lastPathComponent == "short.pdf")
            if let made {
                let merged = try? PDFMaker.create(from: [made, wide])
                check("pdf: existing PDFs are merged in", merged.flatMap { PDFDocument(url: $0)?.pageCount } == (doc?.pageCount ?? 0) + 1)
            }
        }

        // Trash
        try? FileOps.trash([a.appendingPathComponent("Notes.md")])
        check("move to trash", !fm.fileExists(atPath: a.appendingPathComponent("Notes.md").path))

        return failures
    }
}
