import SwiftUI

struct SettingsView: View {
    @AppStorage(Prefs.startPath) private var startPath = NSHomeDirectory()
    @AppStorage(Prefs.defaultView) private var defaultView = ViewMode.list.rawValue
    @AppStorage(Prefs.dualDefault) private var dualDefault = true
    @AppStorage(Prefs.rightShelfDefault) private var rightShelf = true
    @AppStorage(Prefs.showHidden) private var showHidden = false
    @AppStorage(Prefs.foldersFirst) private var foldersFirst = true
    @AppStorage(Prefs.calcSizes) private var calcSizes = false

    var body: some View {
        Form {
            Section("New Windows") {
                LabeledContent("Start in") {
                    HStack {
                        Text((startPath as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        Button("Choose…") {
                            if let u = Panels.chooseFolder(startingAt: URL(fileURLWithPath: startPath)) { startPath = u.path }
                        }
                    }
                }
                Picker("Default view", selection: $defaultView) {
                    ForEach(ViewMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Open with the dual browser", isOn: $dualDefault)
                Toggle("Show the right shelf", isOn: $rightShelf)
            }
            Section("Browsing") {
                Toggle("Show hidden files", isOn: $showHidden)
                Toggle("Keep folders on top", isOn: $foldersFirst)
                Toggle("Calculate folder sizes in list view", isOn: $calcSizes)
            }
            Section {
                Text("Changes apply to new windows and the next time a folder reloads (⌘R).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}
