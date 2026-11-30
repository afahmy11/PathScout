# PathScout

A native macOS file browser modelled on Cocoatech's **Path Finder** (studied from Path Finder 26.1 installed on this Mac): dual browser, tabs, shelves with modules, drop stack, batch rename, folder compare/sync and more. Written in SwiftUI with a few AppKit pieces. No third-party code.

## Build and run

```bash
./build.sh            # builds build/PathScout.app
./build.sh --install  # also copies it to ~/Applications
open build/PathScout.app
```

Only the Swift compiler is needed (Xcode or the Command Line Tools). The script calls `swiftc` directly, because SwiftPM in the installed Command Line Tools has a broken manifest library. With the Command Line Tools it also picks the macOS 26 SDK, because the macOS 27 SDK needs a SwiftUI macro plugin that only ships with Xcode.

To browse protected folders (Desktop, Documents, external drives, Mail data…) macOS will ask for permission; for everything, add PathScout under **System Settings › Privacy & Security › Full Disk Access**.

## Features

| Area | What you get |
|---|---|
| Browser | List with disclosure triangles: expand folders and Finder aliases to folders in place (→/← keys too), bold folders, italic aliases, short dates, right-aligned sizes (sortable, hideable columns; View › Reset List Columns), Icons (Quick Look thumbnails, size slider), Columns (Miller columns with preview) |
| Dual browser | Side-by-side or stacked panes, drag the divider (double-click resets), swap panes, F5/F6 copy/move to the other pane, click a pane to make it active |
| Tabs | Per-pane tabs, ⌘T / ⌘W, ⌃⇥ to cycle, drop files on a tab to move them there |
| Path navigator | Clickable breadcrumbs, chevrons pop up sub-folders, drop onto a crumb, double-click or ✎ to type a path |
| Filter | Live per-pane filter field (⌘F) |
| Sidebar | Collapsible Favorites (drag folders in, reorder, remove), Devices (free space, Eject) and Recent folders; a module slot under them (e.g. Preview), resizable |
| Bookmarks bar | One-click folders/files, drag to add, drop files onto a bookmark |
| Shelves | Right shelf (two stacked slots), bottom shelf and sidebar slot; each can show any module, drag to resize. Move a module with the sidebar icon in its header (or View › Preview in Sidebar, ⌥⌘P). The layout is remembered |
| Modules | Preview (Quick Look, with Copy Text/Image/PDF/File and Edit: text files open in a built-in editor with Save/Revert, other files in their default app), Info (sizes, dates, owner, permissions, inode, xattrs, image size), Permissions (rwx editor + lock), Hex Viewer, Terminal (runs zsh in the current folder; `cd` moves the browser), Size Browser (what is using space), Drop Stack |
| File operations | New folder/file, New folder with selection, rename, duplicate, alias, symbolic link, compress/decompress (zip, tar.*), copy/cut/paste, drag and drop (⌥ forces copy), move to trash, tags, Open With, Reveal in Finder, Open in Terminal, Copy Path |
| Tools | Batch Rename (replace/regex, prefix/suffix, case, numbering, live preview with clash detection), Compare & Synchronize Folders, Find Duplicates (SHA-256), Directory Listing (copy/save), Select by Pattern (wildcard/contains/regex), Go to Folder, Create PDF from images and text files (one page per image, text flows over A4 pages, PDFs merged) |
| Services | Right-click files or a folder (or empty space for the current folder) › Services: the same macOS Services and Quick Actions Finder offers for those items, grouped like Finder, honouring the ones switched off in Keyboard › Keyboard Shortcuts › Services |
| Session | Windows reopen as you left them: panes, tabs and their folders, view, sort, icon size, hidden files, shelves, splits, modules, window size; list column widths/order are remembered too |
| Look | Path Finder 26's own settings: system font 13 pt lists, monochrome sidebar glyphs, 11 pt modules, Menlo 11 text/hex/terminal, Size Browser with 32 pt icons and bold names |
| Other | Show hidden files, folder size calculation, Quick Look (space / ⌘Y), live refresh when folders change, Settings window |

## Keyboard shortcuts

| Action | Keys |
|---|---|
| New tab / close tab | ⌘T / ⌘W |
| New folder / new file / folder with selection | ⇧⌘N / ⌥⌘N / ⌃⌘N |
| Open / enclosing folder | ⌘O or ⌘↓ / ⌘↑ |
| Back / forward | ⌘[ / ⌘] |
| List / Icons / Columns | ⌘1 / ⌘2 / ⌘3 |
| Rename (in place in list view; or click the selected name) | ↩ |
| Quick Look | Space or ⌘Y |
| Get Info | ⌘I |
| Duplicate / alias | ⌘D / ⌃⌘A |
| Move to Trash | ⌘⌫ |
| Copy path / copy contents | ⌥⌘C / ⌃⌘C |
| Edit file | ⌥⌘E (⌘S saves in the editor) |
| Preview in sidebar | ⌥⌘P |
| Show hidden files | ⇧⌘. |
| Dual browser / swap panes / switch pane | ⌘U / ⌥⌘U / ⌥⇥ |
| Copy / move to other pane | F5 / F6 |
| Right shelf / bottom shelf / bookmarks bar | ⌥⌘R / ⌥⌘B / ⇧⌘B |
| Batch rename / go to folder / select by pattern | ⇧⌘R / ⇧⌘G / ⌥⌘S |
| Home, Desktop, Documents, Applications, Utilities, Computer | ⇧⌘H, ⇧⌘D, ⇧⌘O, ⇧⌘A, ⇧⌘U, ⇧⌘C |
| Downloads | ⌥⌘L |
| Filter folder | ⌘F |
| Reload | ⌘R |

## Developer flags

```bash
APP=build/PathScout.app/Contents/MacOS/PathScout
$APP --selftest /tmp/pathscout-test      # runs the file-operation engine against real files, prints PASS/FAIL
$APP --dump-menu                         # prints the menu bar with shortcuts
$APP --path ~/Downloads --path2 ~/Documents --dual --view icons --bottom shell --right hex \
     --snapshot /tmp/shot.png --delay 4  # opens a window in that state, saves PNGs of the windows, quits
```

Launches with state-changing flags (`--path`, `--view`, `--selftest`…) never read or overwrite the saved session; `--snapshot`, `--delay` and `--dump-menu` alone do restore it.

`--perform-service "<title>" <path>` runs one Service on a file (for testing).

`--sheet batchRename|compare|duplicates|listing|goto|rename` opens a tool sheet at launch; `--sidebar <module>`, `--select <name>` and `--edit` set up the sidebar slot, selection and editor.

## Not included (compared with Path Finder)

Cloud/Dropbox/S3 upload, disc burning, secure delete, rich-text editing (the editor is plain text, up to 10 MB), a real PTY terminal (the Terminal module runs one command at a time, without interactive programs such as `vim`), AppleScript dictionary, plugins, desktop replacement and Finder-style inline rename.

## Layout

```
Sources/PathScout/
  App.swift, Commands.swift, SelfTest.swift
  Model/      FileItem, BrowserTab + PaneModel, WindowModel (all actions), Stores (prefs, sidebar, bookmarks, recents)
  Services/   FileOps (copy/move/rename/compress…), FileSystem (loader, sizes, watcher, shell), ShellSession, QuickLook, Utilities
  Views/      MainWindow, Sidebar, Settings
    Browser/  PaneView (tabs, path bar, status bar), Browsers (list/icon/column), Common (context menu, cells)
    Modules/  Shelf + the seven modules
    Tools/    Batch rename, compare/sync, duplicates, go to folder, select by pattern, directory listing
```
